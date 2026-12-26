"""Pure editor settings transforms. The supplied hooks.py fragment defines the events."""
from __future__ import annotations

import json
import math
import re
import shlex


_INVALID = (ValueError, TypeError, OverflowError, RecursionError)
_OFF = {"disabled": True, "enabled": False, "hooksEnabled": False,
        "disableAllHooks": True, "allowManagedHooksOnly": True}
_BUNDLES = ("/Hylium.app/Contents/Resources/Integrations/hooks.py",
            "/Hylium Nocturn.app/Contents/Resources/Integrations/hooks.py")


def _require(condition):
    if not condition:
        raise ValueError


def _unique(pairs):
    obj = dict(pairs)
    _require(len(obj) == len(pairs))
    return obj


def _finite(token):
    number = float(token)
    _require(math.isfinite(number))  # Includes exponent overflow, not just NaN/Infinity.
    return number


def _text(value):
    return isinstance(value, str) and value.strip() and "\0" not in value


def _disabled(obj):
    for key in _OFF:
        if key in obj:
            _require(type(obj[key]) is bool)
    return any(obj.get(key) is off for key, off in _OFF.items())


def _validate(source, settings, enabling):
    _require(isinstance(settings, dict))
    _require(not _disabled(settings) or not enabling)
    if source == "cursor" and "version" in settings:
        _require(type(settings["version"]) is int and settings["version"] == 1)
    hooks = settings.get("hooks", {})
    _require(isinstance(hooks, dict))
    for event, entries in hooks.items():
        _require(_text(event) and isinstance(entries, list))
        for entry in entries:
            _require(isinstance(entry, dict) and isinstance(entry.get("matcher", ""), str))
            if source == "claude":
                _disabled(entry)  # Check types even on unrelated groups.
                _require(isinstance(entry.get("hooks"), list))
                handlers = entry["hooks"]
            else:
                handlers = [entry]
            for handler in handlers:
                _require(isinstance(handler, dict))
                _disabled(handler)
                kind = handler.get("type", "command" if source == "cursor" else None)
                _require(_text(kind))
                if kind == "command" or "command" in handler:
                    _require(_text(handler.get("command")))
                if "timeout" in handler:
                    timeout = handler["timeout"]
                    _require(type(timeout) in (int, float) and math.isfinite(timeout) and timeout > 0)
                for key in ("async", "failClosed"):
                    _require(key not in handler or type(handler[key]) is bool)
                _require(isinstance(handler.get("onFailure", ""), str))
    return hooks


def _invocation(command, source):
    """Accept only the literal shell forms emitted by hooks.py and Copy hooks."""
    if " -I -B " not in command or not command.endswith(" " + source):
        return None
    try:
        args = shlex.split(command)
    except ValueError:
        return None  # An unrelated command need not even be POSIX shell syntax.
    launcher = args[:-4]
    if launcher != ["/usr/bin/env", "python3"]:
        if len(launcher) != 1 or not re.fullmatch(r"/(?:[^/]+/)*python(?:3(?:\.[0-9]+)?)?", launcher[0]):
            return None
    if args[-4:-2] != ["-I", "-B"] or args[-1] != source:
        return None
    path = args[-2]
    if not path.startswith("/") or not path.endswith("/hooks.py"):
        return None
    if any(part in ("", ".", "..") for part in path.split("/")[1:]):
        return None
    # Splitting alone loses whether the shell would expand a substitution.
    quoted = "'" + path.replace("'", "'\\''") + "'"
    copied = f"/usr/bin/env python3 -I -B {quoted} {source}"
    if command != shlex.join(args) and command != copied:
        return None
    return launcher, path


def _template(source, template):
    hooks = _validate(source, template, True)
    keys = {"hooks", "version"} if source == "cursor" else {"hooks"}
    _require(hooks and set(template) == keys)
    command = None
    for entries in hooks.values():
        _require(len(entries) == 1)
        handler = entries[0]
        if source == "claude":
            _require(set(handler) == {"hooks"} and len(handler["hooks"]) == 1)
            handler = handler["hooks"][0]
            _require(handler.keys() <= {"type", "command", "timeout", "async", "onFailure"})
        else:
            _require(handler.keys() <= {"command", "timeout", "failClosed"})
        _require(handler.get("type", "command") == "command")
        _require(command is None or command == handler["command"])
        command = handler["command"]
    invocation = _invocation(command, source)
    _require(invocation is not None)
    return invocation[0]


def _owned(source, handler, desired, launcher):
    if handler.get("type", "command") != "command":
        return False
    command = handler["command"]
    if command == desired["command"]:
        return True
    old = _invocation(command, source)
    return (old is not None and old[0] in (launcher, ["/usr/bin/python3"], ["/usr/bin/env", "python3"])
            and old[1].endswith(_BUNDLES))


def _event(source, entries, target, launcher, enabled):
    claude = source == "claude"
    desired = target["hooks"][0] if claude else target
    result = []
    found = installed = False
    for entry in entries:
        handlers = entry["hooks"] if claude else [entry]
        kept = []
        for handler in handlers:
            if not _owned(source, handler, desired, launcher):
                kept.append(handler)
                continue
            found = True
            if enabled:
                _require(not _disabled(entry) and not _disabled(handler))
                # A scoped group doesn't cover the whole event. Leave its siblings
                # and matcher alone and install our unfiltered group separately.
                if not installed and entry.get("matcher", "") in ("", "*"):
                    kept.append({**handler, **desired})
                    installed = True
        if not claude:
            result.extend(kept)
        elif kept or not handlers or entry.keys() - {"matcher", "hooks"}:
            result.append({**entry, "hooks": kept})
    if enabled and not installed:
        result.append(target)
    return result, found


def _merge(source, current, template, enabled):
    _require(source in ("claude", "cursor") and type(enabled) is bool)
    _require(current is None or isinstance(current, bytes))
    launcher = _template(source, template)
    settings = {} if current is None else json.loads(
        current.decode("utf-8"), object_pairs_hook=_unique, parse_float=_finite, parse_constant=_finite)
    _validate(source, settings, enabled)
    changed = found = False
    if enabled and source == "cursor" and "version" not in settings:
        settings["version"] = 1
        changed = True
    hooks = settings.setdefault("hooks", {})
    for event, targets in template["hooks"].items():
        before = hooks.get(event, [])
        after, owned = _event(source, before, targets[0], launcher, enabled)
        found |= owned
        if after != before:
            changed = True
            if after:
                hooks[event] = after
            else:
                del hooks[event]
    if not changed:
        return current, found
    text = json.dumps(settings, indent=2, ensure_ascii=False, allow_nan=False)
    return (text + "\n").encode("utf-8"), found


def configure(source: str, current: bytes | None, template: dict, enabled: bool) -> bytes | None:
    """Return original bytes on a no-op. A valid opt-out blocks install, not cleanup."""
    try:
        return _merge(source, current, template, enabled)[0]
    except _INVALID:
        raise ValueError("Invalid or conflicting editor settings.") from None


def status(source: str, current: bytes | None, template: dict) -> str:
    """Installed means enabling would be a byte-for-byte no-op."""
    try:
        updated, found = _merge(source, current, template, True)
    except _INVALID:
        return "conflict"
    if updated == current:
        return "installed"
    return "partial" if found else "absent"
