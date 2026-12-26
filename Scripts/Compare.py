"""Local, aggregate-only release comparison. Run after packaging both apps."""
import pathlib
import re
import statistics
import subprocess
import time
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]

def run(name, exe):
    app = ROOT / name / 'Contents' / 'MacOS' / exe
    start = time.monotonic_ns()
    result = subprocess.run(['/usr/bin/time', '-l', app, '--check'], capture_output=True, text=True, check=True)
    wall = (time.monotonic_ns() - start) / 1e6
    latency = re.search(r'Read in ([\d.]+) ms', result.stdout)
    footprint = re.search(r'(\d+)\s+peak memory footprint', result.stderr)
    if not latency or not footprint:
        raise SystemExit('Missing timing or memory measurement')
    ms, peak = float(latency[1]), int(footprint[1])
    counters = re.findall(r'sessions=(\d+) known=(\d+) tokens=(\d+)', result.stdout)
    states = re.findall(r'^Working=.*$', result.stdout, re.MULTILINE)
    if len(counters) != 2 or len(states) != 2 or re.search(r'warnings=[1-9]', result.stdout):
        raise SystemExit('Two healthy sources required')
    return (ms, wall, peak), (counters, states)

# Pass a previous Blood bundle to compare two native versions instead of SwiftUI.
previous = len(sys.argv)>1
apps = [(sys.argv[1], 'AgentDashboardBlood') if previous else ('dist/Agent Dashboard.app', 'AgentDashboard'),
        ('dist/Hylium Nocturn.app', 'AgentDashboardBlood')]
readings = [[], []]
for app in apps:
    run(*app)
matched = 0
rounds = 21 if previous else 7
for i in range(rounds):
    order = [i % 2, 1 - i % 2]
    results = {idx: run(*apps[idx]) for idx in order}
    for idx in order:
        readings[idx].append(results[idx][0])
    matched += (results[0][1] == results[1][1])
for app, samples in zip(apps, readings):
    print(app[0])
    for metric, values in zip(('read ms', 'process ms', 'peak bytes'), zip(*samples)):
        p95 = sorted(values)[(95 * len(values) + 99) // 100 - 1]
        print(f'  {metric}: median={statistics.median(values):.2f} min={min(values):.2f} p95={p95:.2f} max={max(values):.2f}')
print(f'Exact aggregate matches (live records can change): {matched}/{rounds}')
if not matched:
    raise SystemExit('No matching pair; investigate')
old, new = ([x[0] for x in group] for group in readings)
allowance = max(statistics.median(old) * 0.15, max(old) - min(old)) if previous else statistics.median(old) * .10
if statistics.median(new) > statistics.median(old) + allowance:
    raise SystemExit('Metadata latency exceeded regression allowance')