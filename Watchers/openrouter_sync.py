"""One-shot Hylium Nocturn snapshot. Run manually, without arguments.
Use a secret manager to supply OPENROUTER_API_KEY in the helper process environment:

python3 -I -B Watchers/openrouter_sync.py

Exit 0 after publication, 1 on failure. Never print the request, response or errors.
"""
from contextlib import closing, ExitStack, suppress
from decimal import Decimal, ROUND_HALF_UP
import http.client
import json
import os
from pathlib import Path
import ssl
import stat
import sys
import time


MAX_BYTES = 64 * 1024
MAX_USD = Decimal(2**63 - 1).scaleb(-6)  # Signed 64-bit microUSD.
SNAPSHOT = "openrouter.json"


def fetch(key):
    if not key or not key.isascii() or not key.isprintable() or " " in key:
        raise ValueError

    # TLS_CLIENT verifies certificates and hostnames. Construct directly so that
    # SSLKEYLOGFILE cannot enable session-key logging via create_default_context.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_default_certs()
    # A direct connection has no proxy discovery or redirect handler.
    with closing(http.client.HTTPSConnection("openrouter.ai", timeout=10, context=context)) as client:
        client.set_debuglevel(0)
        client.request("GET", "/api/v1/key", headers={"Authorization": "Bearer " + key,
                                                      "Accept": "application/json"})
        with client.getresponse() as response:
            if response.status != 200:
                raise ValueError
            length = response.getheader("Content-Length")
            if length is not None:
                if response.chunked or not length.isdigit() or int(length) > MAX_BYTES:
                    raise ValueError
                length = int(length)
            raw = response.read(MAX_BYTES + 1)
            if len(raw) > MAX_BYTES or (length is not None and len(raw) != length):
                raise ValueError
            return raw


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError
    return fields


def reject_constant(_):
    raise ValueError  # NaN and infinities are not JSON numbers.


def micro_usd(value):
    if value is None:
        return None
    if not isinstance(value, Decimal) or not value.is_finite() or not 0 <= value <= MAX_USD:
        raise ValueError
    # Round once in decimal, including values exactly halfway between microUSD.
    return int(value.quantize(Decimal("0.000001"), rounding=ROUND_HALF_UP) * 1_000_000)


def snapshot(raw):
    envelope = json.loads(raw.decode("utf-8"), parse_int=Decimal, parse_float=Decimal,
                          parse_constant=reject_constant, object_pairs_hook=unique_fields)
    if not isinstance(envelope, dict) or not isinstance(envelope.get("data"), dict):
        raise ValueError
    data = envelope["data"]
    reset = data.get("limit_reset")
    result = dict(version=1, captured=int(time.time()),
                  usage=micro_usd(data.get("usage")), daily=micro_usd(data.get("usage_daily")),
                  weekly=micro_usd(data.get("usage_weekly")), monthly=micro_usd(data.get("usage_monthly")),
                  limit=micro_usd(data.get("limit")), remaining=micro_usd(data.get("limit_remaining")),
                  reset=reset if reset in ("daily", "weekly", "monthly") else None)
    if all(result[field] is None for field in ("usage", "daily", "weekly", "monthly")):
        raise ValueError
    if result["limit"] is not None and result["remaining"] is not None and result["remaining"] > result["limit"]:
        raise ValueError
    return result


def snapshot_directory(stack):
    # Pin each component as we walk, never following links or reopening by path.
    home = Path.home()
    if home.anchor != "/" or len(home.parts) < 2 or ".." in home.parts:
        raise ValueError
    folder = home / "Library" / "Application Support" / "Hylium"
    parent = None
    for depth, name in enumerate(folder.parts, 1):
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


def publish(result):
    payload = (json.dumps(result, separators=(",", ":"), allow_nan=False) + "\n").encode("ascii")
    with ExitStack() as stack:
        directory = snapshot_directory(stack)
        with suppress(FileNotFoundError):
            info = os.stat(SNAPSHOT, dir_fd=directory, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid():
                raise PermissionError

        temp = ".openrouter-" + os.urandom(16).hex()
        flags = os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | os.O_WRONLY
        fd = os.open(temp, flags, 0o600, dir_fd=directory)
        try:
            with os.fdopen(fd, "wb") as out:
                os.fchmod(fd, 0o600)
                out.write(payload)
                out.flush()
                os.fsync(fd)
            os.replace(temp, SNAPSHOT, src_dir_fd=directory, dst_dir_fd=directory)
        except BaseException:
            os.unlink(temp, dir_fd=directory)
            raise


def main():
    if len(sys.argv) != 1:
        return 1
    try:
        publish(snapshot(fetch(os.environ.get("OPENROUTER_API_KEY", ""))))
    except (Exception, KeyboardInterrupt):
        # Even a library exception's message can include private input or paths.
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
