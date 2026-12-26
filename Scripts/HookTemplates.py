"""Generate relocatable hook fragments from the actual CLI, not a second event list."""
import json
from pathlib import Path
import shlex
import subprocess
import sys

kit = Path(sys.argv[1]).resolve()
script = kit / 'hooks.py'
for source in ('claude', 'cursor'):
    config = json.loads(subprocess.check_output(
        [sys.executable, '-I', '-B', str(script), '--config', source], timeout=5))
    if not config.get('hooks'):
        raise ValueError('No events')
    def relocate(value):
        if isinstance(value, list):
            return [relocate(v) for v in value]
        if isinstance(value, dict):
            return {k:relocate(v) for k,v in value.items()}
        if isinstance(value, str):
            value = value.replace(shlex.quote(str(script)), '__HYLIUM_HOOK__')
            return value.replace(shlex.quote(sys.executable) + ' -I -B __HYLIUM_HOOK__',
                                 '/usr/bin/env python3 -I -B __HYLIUM_HOOK__')
        return value
    text = json.dumps(relocate(config), indent=2)
    if '__HYLIUM_HOOK__' not in text or str(kit) in text:
        raise ValueError('Non-relocatable hook')
    (kit / (source + '.json')).write_text(text + '\n', encoding='utf-8')