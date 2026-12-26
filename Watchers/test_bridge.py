"""Run the real stdin collector through the native decoder, without a network."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def main():
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(dir=os.environ['TMPDIR']) as tmp:
        home = Path(tmp).resolve()
        agents = home / '.local/state/hylium/agents'
        agents.mkdir(parents=True)
        beat = {'name': 'Pipeline', 'status': 'working', 'updated': int(time.time()),
                'tokens': 0, 'task': 'Index catalog', 'prompt': 'excluded data'}
        (agents / 'example.json').write_text(json.dumps(beat), encoding='utf-8')
        result = subprocess.run([sys.executable, '-I', '-B', '-'], env={'HOME': str(home)},
                                input=(root / 'Watchers/collect.py').read_bytes(),
                                capture_output=True, check=True, timeout=10)
        report = json.loads(result.stdout)
        assert report['v'] == 1 and report['warnings'] == 0 and len(report['agents']) == 1
        assert b'excluded data' not in result.stdout and not result.stderr
        payload = home / 'response.json'
        payload.write_bytes(result.stdout)
        subprocess.run([root / '.build/remote-test', payload], check=True, timeout=5)


if __name__ == '__main__':
    main()
