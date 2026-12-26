"""Compare median hidden-process footprint and CPU, including observed run spread."""
import re
import sys
from pathlib import Path

def sample(path):
    log = Path(path).read_text()
    if log.count('run=') < 3:
        raise SystemExit('Need three successful launches')
    return {name: tuple(map(float, (median, low, high)))
            for name, median, low, high in re.findall(r'^(\w+) median=([\d.]+) min=([\d.]+) max=([\d.]+)', log, re.M)}

before, after = map(sample, sys.argv[1:])
failed = False
for name in ('physicalMiB', 'residentMiB', 'cpu_ms_per_sec', 'interrupt_wakeups_per_sec'):
    baseline, low, _ = before[name]
    current, _, high = after[name]
    print(f'{name}: {baseline:.3f} -> {current:.3f} ({(current / baseline - 1) * 100:+.2f}%)')
    if name in ('physicalMiB', 'cpu_ms_per_sec') and high >= low:
        failed = True
if failed:
    raise SystemExit('Memory or CPU did not improve beyond run spread')
