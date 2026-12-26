"""Run the CLI with an in-memory HTTPS peer and a disposable .build home."""
from contextlib import redirect_stderr, redirect_stdout
import http.client
import io
import json
import os
from pathlib import Path
import runpy
import ssl
import stat
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().with_name("openrouter_sync.py")
KEY = "fixture-only"
VALID = b'{"data":{"usage":0}}'


class OpenRouterSync(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(dir=SCRIPT.parents[1] / ".build")
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name) / "home"
        self.home.mkdir(mode=0o700)
        self.target = self.home / "Library/Application Support/Hylium/openrouter.json"
        self.env = {"HOME": str(self.home), "OPENROUTER_API_KEY": KEY,
                    "HTTPS_PROXY": "https://proxy.invalid", "SSLKEYLOGFILE": str(self.home / "log")}

    def invoke(self, body=VALID, *, status=200, headers=b"", error=None, success=True):
        self.assertTrue(SCRIPT.is_file(), "missing opt-in exporter")
        self.connections = []
        self.peer = mock.Mock()
        stream = io.BytesIO(b"HTTP/1.1 %d Fixture\r\n" % status + headers + b"\r\n" + body)
        self.peer.makefile.return_value = stream
        # Observe HTTP reads, independent of whether the runtime uses readinto on the socket.
        track_reads = mock.patch.object(http.client.HTTPResponse, "read", autospec=True,
                                        side_effect=http.client.HTTPResponse.read)

        def connect(client):
            self.connections.append(client)
            if error is not None:
                raise error
            client.sock = self.peer

        output = io.StringIO()
        with mock.patch.object(os, "environ", self.env), mock.patch.object(sys, "argv", [str(SCRIPT)]), \
                mock.patch("socket.getaddrinfo", side_effect=AssertionError("network forbidden")), \
                mock.patch.object(http.client.HTTPSConnection, "connect", connect), \
                track_reads as self.read, \
                mock.patch.object(ssl.SSLContext, "load_default_certs") as self.load_certs, \
                mock.patch("time.time", return_value=1700000000.75), \
                redirect_stdout(output), redirect_stderr(output), self.assertRaises(SystemExit) as result:
            self.assertEqual(Path.home(), self.home)
            runpy.run_path(str(SCRIPT), run_name="__main__")
        self.assertEqual(output.getvalue(), "")
        self.assertEqual(result.exception.code, 0 if success else 1)
        self.assertFalse((self.home / "log").exists())

    def test_single_direct_get_and_private_numeric_snapshot(self):
        self.invoke(b'''{"data":{"usage":1.2345675,"usage_daily":0,"usage_weekly":0.00000049,
                     "usage_monthly":12.034567,"limit":50.01,"limit_remaining":null,
                     "limit_reset":"weekly","label":"private","key":"fixture-only",
                     "url":"https://private.invalid","id":"private","captured":42}}''')
        client, = self.connections
        self.assertEqual((client.host, client.port, client.debuglevel), ("openrouter.ai", 443, 0))
        self.assertTrue(0 < client.timeout <= 30)
        self.assertTrue(client._context.check_hostname)
        self.assertEqual(client._context.verify_mode, ssl.CERT_REQUIRED)
        self.assertIsNone(getattr(client._context, "keylog_filename", None))
        self.load_certs.assert_called_once()
        self.peer.sendall.assert_called_once()
        wire = self.peer.sendall.call_args.args[0]
        self.assertTrue(wire.startswith(b"GET /api/v1/key HTTP/1.1\r\nHost: openrouter.ai\r\n"))
        self.assertIn(b"\r\nAuthorization: Bearer fixture-only\r\n", wire)
        self.assertTrue(wire.endswith(b"\r\n\r\n"))
        snapshot = json.loads(self.target.read_bytes())
        self.assertEqual(snapshot, dict(version=1, captured=1700000000, usage=1234568, daily=0,
                                        weekly=0, monthly=12034567, limit=50010000,
                                        remaining=None, reset="weekly"))
        for value in snapshot.values():
            if value not in (None, "weekly"):
                self.assertIs(type(value), int)
        self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), 0o600)
        self.assertEqual(self.target.stat().st_uid, os.geteuid())
        self.assertEqual(stat.S_IMODE(self.target.parent.stat().st_mode), 0o700)
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])

    def seed(self):
        self.target.parent.mkdir(parents=True)
        self.target.write_bytes(b"previous")
        self.target.chmod(0o600)

    def assert_preserved(self):
        self.assertEqual(self.target.read_bytes(), b"previous")
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])

    def test_missing_or_unsafe_key_never_connects(self):
        del self.env["OPENROUTER_API_KEY"]
        self.invoke(success=False)
        self.assertFalse(self.connections)
        for key in ("", " ", "two words", "a\r\nX: b", "a\tb", "a\x7f", "clé", "a\0b"):
            with self.subTest(key=key):
                self.env["OPENROUTER_API_KEY"] = key
                self.invoke(success=False)
                self.assertFalse(self.connections)
        self.assertEqual(list(self.home.iterdir()), [])

    def test_status_errors_never_follow_redirects_retry_or_read_body(self):
        self.seed()
        for status in (301, 302, 303, 307, 308, 401, 429, 500):
            with self.subTest(status=status):
                self.invoke(status=status, headers=b"Location: https://private.invalid/\r\n", success=False)
                self.assertEqual(len(self.connections), 1)
                self.peer.sendall.assert_called_once()
                self.read.assert_not_called()
                self.assert_preserved()

    def test_transport_failure_is_silent_and_not_retried(self):
        self.seed()
        for error in (TimeoutError(KEY), ssl.SSLError("private")):
            self.invoke(error=error, success=False)
            self.assertEqual(len(self.connections), 1)
            self.assert_preserved()

    def test_response_limit_and_truncation(self):
        self.seed()
        self.invoke(VALID.ljust(65537), success=False)
        self.read.assert_called_once_with(mock.ANY, 65537)
        self.assert_preserved()
        self.invoke(headers=b"Content-Length: 65537\r\n", success=False)
        self.read.assert_not_called()
        self.assert_preserved()
        self.invoke(headers=b"Content-Length: 100\r\n", success=False)
        self.assert_preserved()
        self.invoke(VALID.ljust(65536), headers=b"Content-Length: 65536\r\n")
        self.assertEqual(json.loads(self.target.read_bytes())["usage"], 0)

    def test_rejects_malformed_ambiguous_or_missing_usage(self):
        self.seed()
        for body in (b"", b"\xff", b"{", b"[]", b"{}", b'{"data":[]}', b'{"data":null}',
                     b'{"data":{"limit":12,"limit_remaining":3}}',
                     b'{"data":{"usage":null,"usage_daily":null,"usage_weekly":null,"usage_monthly":null}}',
                     b'{"data":{"usage":false,"usage":0}}'):
            with self.subTest(body=body):
                self.invoke(body, success=False)
                self.assert_preserved()

    def test_inconsistent_limit_preserves_snapshot(self):
        self.invoke()
        before = self.target.read_bytes()
        self.invoke(b'{"data":{"usage":1,"limit":2,"limit_remaining":3}}', success=False)
        self.assertEqual(self.target.read_bytes(), before)

    def test_invalid_amount_rejects_whole_snapshot(self):
        self.seed()
        for field, bad in (("usage", "true"), ("usage_daily", "false"), ("usage_weekly", "-1e-30"),
                           ("usage_monthly", '"3"'), ("limit", "-1"), ("limit_remaining", "{}"),
                           ("usage", "NaN"), ("limit", "Infinity"), ("limit", "-Infinity"),
                           ("usage", "1e99999999"), ("usage_daily", "9223372036854.775808")):
            with self.subTest(field=field, value=bad):
                other = "usage_daily" if field == "usage" else "usage"
                body = '{"data":{"%s":0,"%s":%s}}' % (other, field, bad)
                self.invoke(body.encode(), success=False)
                self.assert_preserved()

    def test_partial_usage_decimal_boundaries_and_reset_allowlist(self):
        for reset in ("daily", "monthly", "Weekly", "private", ["daily"], None):
            with self.subTest(reset=reset):
                body = '''{"data":{"usage":null,"usage_daily":5e-7,"usage_weekly":9223372036854.775807,
                           "limit_remaining":0.00000049999999999999999999999999999,"limit_reset":%s}}'''
                self.invoke((body % json.dumps(reset)).encode())
                self.assertEqual(json.loads(self.target.read_bytes()),
                                 dict(version=1, captured=1700000000, usage=None, daily=1,
                                      weekly=9223372036854775807, monthly=None, limit=None,
                                      remaining=0, reset=reset if reset in ("daily", "monthly") else None))

    def test_rejects_linked_directories_and_snapshot(self):
        self.seed()
        moved = self.home.parent / "moved"
        for path in (self.home, self.home / "Library", self.target.parent.parent, self.target.parent, self.target):
            with self.subTest(path=path.name):
                path.rename(moved)
                path.symlink_to(moved)
                self.invoke(success=False)
                self.assertTrue(path.is_symlink())
                self.assert_preserved()
                path.unlink()
                moved.rename(path)
        os.link(self.target, moved)
        self.invoke(success=False)
        self.assert_preserved()
        self.target.unlink()
        self.target.symlink_to(self.home / "absent")
        self.invoke(success=False)
        self.assertTrue(self.target.is_symlink())
        self.assertFalse((self.home / "absent").exists())

    def test_untrusted_directory_cannot_receive_snapshot(self):
        self.seed()
        self.target.parent.chmod(0o777)
        self.invoke(success=False)
        self.assert_preserved()

    def test_atomic_publication_and_cleanup_after_write_failure(self):
        self.seed()
        for operation in ("os.fsync", "os.replace"):
            with mock.patch(operation, side_effect=OSError("private path")) as fail:
                self.invoke(success=False)
                fail.assert_called_once()
            self.assert_preserved()
        with self.target.open("rb") as old:
            self.invoke()
            self.assertEqual(old.read(), b"previous")
            self.assertEqual(json.loads(self.target.read_bytes())["usage"], 0)
            self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
