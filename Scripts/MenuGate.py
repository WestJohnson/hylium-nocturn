"""Local release check: pass a folder with old/new-menu and old/new-hidden .txt logs."""
import re
import sys
from pathlib import Path

folder = Path(sys.argv[1])


def load(build, test):
    data = (folder / f'{build}-{test}.txt').read_text()
    if test == 'hidden' and data.count('run=') < 3:
        raise SystemExit('Missing hidden launches')
    return {row[0]: {key: float(val) for key, val in
                     re.findall(r'(\w+)=([0-9.]+)', ' '.join(row[1:]))}
            for row in map(str.split, data.splitlines()) if row and 'median=' in ' '.join(row)}


old = load('old', 'hidden')
new = load('new', 'hidden')
menu = load('new', 'menu')
if menu['menu']['n'] < 201 or menu['card']['n'] < 101:
    raise SystemExit('Not enough menu samples')
ram = old['physicalMiB']
limits = {
    'hidden MiB': (new['physicalMiB']['median'], ram['median'] + max(2, ram['max'] - ram['min'])),
    'hidden CPU ms/s': (new['cpu_ms_per_sec']['median'], 1.0),
    'warm menu p95 us': (menu['menu']['p95'], 2000),
    'usage card paint p95 us': (menu['card']['p95'], 2000),
    'overview paint p95 us': (menu['overview']['p95'], 8333),
}
for name, (value, limit) in limits.items():
    print(f'{name}: {value:.3f} / {limit:.3f}  {"OK" if value <= limit else "OVER"}')
if any(value > limit for value, limit in limits.values()):
    raise SystemExit('Review failed performance checks')
