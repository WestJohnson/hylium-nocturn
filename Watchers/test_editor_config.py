"""In-memory examples of hooks.py --config and the packaged Copy hooks command."""
import copy
import json
import shlex
import unittest

from editor_config import configure, status


SCRIPT = "/Applications/Hylium Nocturn.app/Contents/Resources/Integrations/hooks.py"
OLD = "/Old/Hylium.app/Contents/Resources/Integrations/hooks.py"
SOURCES = ("claude", "cursor")


def raw(data):
    return ("  " + json.dumps(data, ensure_ascii=False) + "\r\n").encode()


def decoded(result):
    if not isinstance(result, bytes):
        raise AssertionError("Expected settings bytes")
    return json.loads(result)


def template(source, path=SCRIPT, packaged=False):
    command = shlex.join(["/usr/bin/python3", "-I", "-B", path, source])
    if packaged:
        quoted = "'" + path.replace("'", "'\\''") + "'"
        command = f"/usr/bin/env python3 -I -B {quoted} {source}"
    if source == "cursor":
        entry = {"command": command, "timeout": 2, "failClosed": False}
        return {"version": 1, "hooks": {"sessionStart": [entry], "stop": [entry.copy()]}}
    entry = {"type": "command", "command": command, "timeout": 2, "onFailure": "continue"}
    return {"hooks": {"SessionStart": [{"hooks": [entry]}],
                      "Stop": [{"hooks": [{**entry, "async": True}]}]}}


def first(source, config):
    entry = next(iter(config["hooks"].values()))[0]
    return entry["hooks"][0] if source == "claude" else entry


class EditorConfigTest(unittest.TestCase):
    def test_lifecycle_and_byte_exact_noops(self):
        for source in SOURCES:
            desired = template(source)
            original = copy.deepcopy(desired)
            for missing in (None, b" { }\n", b'{"hooks": {}}'):
                self.assertEqual(status(source, missing, desired), "absent")
                self.assertIs(configure(source, missing, desired, False), missing)
                created = configure(source, missing, desired, True)
                self.assertEqual(decoded(created), desired)
                self.assertEqual(status(source, created, desired), "installed")
                self.assertIs(configure(source, created, desired, True), created)
            existing = raw(desired)
            self.assertIs(configure(source, existing, desired, True), existing)
            removed = configure(source, existing, desired, False)
            self.assertIsInstance(removed, bytes)
            self.assertEqual(decoded(removed).get("hooks", {}), {})
            self.assertEqual(status(source, removed, desired), "absent")
            self.assertIs(configure(source, removed, desired, False), removed)
            self.assertEqual(desired, original)

    def test_claude_mixed_groups_partial_and_remove(self):
        desired = template("claude")
        prompt = {"type": "prompt", "prompt": "check"}
        other = {"type": "command", "command": "mine"}
        before = {"theme": "光", "hooks": {
            "Stop": [{"matcher": "Bash", "hooks": [other]}, {"hooks": []}],
            "SessionStart": [{"hooks": [other, first("claude", desired), prompt]}],
            "Notification": [{"matcher": "*", "hooks": [prompt]}]}, "env": {"B": "x", "A": "y"}}
        self.assertEqual(status("claude", raw(before), desired), "partial")
        result = configure("claude", raw(before), desired, True)
        merged = decoded(result)
        self.assertEqual(list(merged), list(before))
        self.assertEqual(list(merged["hooks"]), list(before["hooks"]))
        self.assertEqual(merged["hooks"]["SessionStart"], before["hooks"]["SessionStart"])
        self.assertEqual(merged["hooks"]["Stop"], before["hooks"]["Stop"] + desired["hooks"]["Stop"])
        self.assertEqual(status("claude", result, desired), "installed")
        before["hooks"]["SessionStart"][0]["hooks"] = [other, prompt]
        self.assertEqual(decoded(configure("claude", result, desired, False)), before)

    def test_cursor_position_duplicates_and_unrelated_events(self):
        desired = template("cursor")
        stale = first("cursor", template("cursor", OLD))
        left, right = {"command": "left", "enabled": False}, {"command": "right"}
        before = {"custom": {"x": 5}, "version": 1,
                  "hooks": {"other": [right], "sessionStart": [left, stale, right, stale], "empty": []}}
        self.assertEqual(status("cursor", raw(before), desired), "partial")
        result = configure("cursor", raw(before), desired, True)
        self.assertEqual(decoded(result)["hooks"]["sessionStart"], [left, first("cursor", desired), right])
        self.assertIs(configure("cursor", result, desired, True), result)
        before["hooks"]["sessionStart"] = [left, right]
        self.assertEqual(decoded(configure("cursor", result, desired, False)), before)

    def test_scoped_group_does_not_cover_whole_event(self):
        desired = template("claude")
        group = {"matcher": "startup", "hooks": [{"type": "command", "command": "mine"}]}
        scoped = copy.deepcopy(desired)
        scoped["hooks"]["SessionStart"] = [copy.deepcopy(group)]
        scoped["hooks"]["SessionStart"][0]["hooks"].append(first("claude", desired))
        self.assertEqual(status("claude", raw(scoped), desired), "partial")
        after = configure("claude", raw(scoped), desired, True)
        self.assertEqual(decoded(after)["hooks"]["SessionStart"], [group] + desired["hooks"]["SessionStart"])
        self.assertIs(configure("claude", after, desired, True), after)
        removed = configure("claude", raw(scoped), desired, False)
        self.assertEqual(decoded(removed), {"hooks": {"SessionStart": [group]}})

    def test_moved_bundles_and_legacy_shell_quoting(self):
        for source in SOURCES:
            desired = template(source, "/New Kit/Watchers/hooks.py")
            for path in (OLD, "/Archive/O'Brien $(false)" + SCRIPT):
                for packaged in (False, True):
                    with self.subTest(source=source, path=path, packaged=packaged):
                        stale = raw(template(source, path, packaged))
                        self.assertEqual(status(source, stale, desired), "partial")
                        updated = configure(source, stale, desired, True)
                        self.assertEqual(decoded(updated), desired)
                        self.assertEqual(status(source, updated, desired), "installed")
                        removed = configure(source, stale, desired, False)
                        self.assertEqual(status(source, removed, desired), "absent")

    def test_foreign_commands_are_never_claimed(self):
        for source in SOURCES:
            desired = template(source)
            old = first(source, template(source, OLD))["command"]
            for command in (old + " && other", "echo " + old, old + " extra", "'unclosed",
                            old.replace(OLD, "/private/hooks.py"), old.replace("Hylium", "NotHylium"),
                            old.replace("/Old/", "/$(other)/"), old.replace("/Old/", "/Old/../"),
                            old.replace("/usr/bin/python3", "/bin/bash"), old.replace(" -I", ""),
                            old.replace("/usr/bin/python3", "/unknown/python3"),
                            old.replace(source, "claude" if source == "cursor" else "cursor")):
                with self.subTest(source=source, command=command):
                    foreign = template(source)
                    for entries in foreign["hooks"].values():
                        handler = entries[0]["hooks"][0] if source == "claude" else entries[0]
                        handler["command"] = command
                    current = raw(foreign)
                    self.assertEqual(status(source, current, desired), "absent")
                    self.assertIs(configure(source, current, desired, False), current)
                    installed = configure(source, current, desired, True)
                    self.assertEqual(decoded(configure(source, installed, desired, False)), foreign)

    def assert_conflict(self, source, current, desired, operations=(True, False)):
        self.assertEqual(status(source, current, desired), "conflict")
        for enabled in operations:
            with self.assertRaises(ValueError) as error:
                configure(source, current, desired, enabled)
            self.assertEqual(str(error.exception), "Invalid or conflicting editor settings.")

    def test_rejects_invalid_json_at_any_depth(self):
        for source in SOURCES:
            for current in (b"", b"\xff", b"[]", b"null", b'{"private":', b'{} {}',
                            b'{"private":1,"private":2}', b'{"x":[{"a":0,"\\u0061":0}]}',
                            b'{"x":[NaN]}', b'{"x":Infinity}', b'{"x":-Infinity}', b'{"x":1e999}',
                            b'{"hooks":null}', b'{"hooks":{"extra":{}}}', b'{"hooks":{"extra":[42]}}',
                            b'{"hooks":{"extra":[{}]}}', b"[" * 2000 + b"]" * 2000, "{}"):
                with self.subTest(source=source, current=current):
                    self.assert_conflict(source, current, template(source))

    def test_rejects_unsafe_structure_and_field_types(self):
        for version in (None, True, 1.0, "1", 2):
            self.assert_conflict("cursor", raw({"version": version}), template("cursor"))
        for group in ({"hooks": {}}, {"hooks": [None]}, {"matcher": False, "hooks": []},
                      {"hooks": [{"type": "command"}]}, {"hooks": [{"type": 1}]}):
            self.assert_conflict("claude", raw({"hooks": {"Stop": [group]}}), template("claude"))
        for source in SOURCES:
            for key, value in (("command", []), ("command", ""), ("timeout", True), ("disabled", 1)):
                bad = template(source)
                first(source, bad)[key] = value
                self.assert_conflict(source, raw(bad), template(source))
                self.assert_conflict(source, None, bad)
            self.assert_conflict(source, None, {"hooks": {}})
            self.assert_conflict(source, None, template(source, "/tmp/other.py"))
            with self.assertRaises(ValueError):
                configure(source, None, template(source), 1)  # type: ignore  # int, not bool
        self.assert_conflict("other", None, template("claude"))
        self.assert_conflict("claude", None, template("cursor"))

    def test_disabled_settings_cannot_be_bypassed(self):
        for source, flag, value in (("claude", "disableAllHooks", True), ("claude", "allowManagedHooksOnly", True),
                                    ("cursor", "enabled", False), ("cursor", "disabled", True)):
            desired = template(source)
            self.assert_conflict(source, raw({flag: value}), desired, (True,))
            self.assert_conflict(source, raw({flag: "false"}), desired)
            disabled = {**desired, flag: value}
            removed = decoded(configure(source, raw(disabled), desired, False))
            self.assertIs(removed[flag], value)
            self.assertEqual(removed["hooks"], {})
            current = template(source)
            first(source, current)["enabled"] = False
            self.assert_conflict(source, raw(current), desired, (True,))
        current = template("claude")
        current["hooks"]["SessionStart"][0]["disabled"] = True
        self.assert_conflict("claude", raw(current), template("claude"), (True,))


if __name__ == "__main__":
    unittest.main()
