"""Check the actual Python-to-AppKit file contract without a network or Keychain."""
from pathlib import Path
import os
import subprocess
import tempfile
from unittest.mock import patch
import openrouter_sync as sync

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(dir=root / ".build") as home:
    with patch.dict(os.environ, {"HOME": home}), patch.object(sync.time, "time", return_value=1700000000):
        assert Path.home() == Path(home)
        sync.publish(sync.snapshot(b'{"data":{"usage":1.2345675,"usage_daily":0,"usage_monthly":5e-7,"limit_remaining":0,"limit_reset":"weekly"}}'))
    subprocess.run([root / ".build/provider-test", home], check=True)
