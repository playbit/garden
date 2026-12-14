"""Hand-audited creation sites, pinned to d575165b. X requires export on
some path, P follows the provider, L is local in the callers inspected."""
from collections import Counter
from pathlib import Path
import re
import subprocess

export = {
    'sys/desktop/root': {12, 16, 17, 18, 19, 20, 21, 28, 35, 36, 37},
    'sys/gpu': {236, 258, 259, 336, 337},
    'sys/quic': {115, 116, 269, 270, 285, 286},
    'sys/ap': {659},
    'sys/ap/channel': {257, 258, 259},
    'sys/link': {32, 33, 270, 275, 276, 493},
    'std/fs': {116, 117},
    'std/quic': {46, 71},
    'std/ui/image': {68},
}
provider = {'sys/fs/shared': {112, 113}, 'sys/fs/transfer': {174, 175}, 'sys/fs/web_read': {80}}
files = subprocess.check_output(['git', 'ls-files', 'src/**/*.g'], text=True)
totals = Counter()
for file in files.splitlines():
    path = Path(file)
    name = path.relative_to('src').with_suffix('').as_posix()
    for line, text in enumerate(path.read_text().splitlines(), 1):
        if not re.match(r'^\s*(let|var) .+ = channel ', text):
            continue
        if name.startswith('tests/'):
            totals['example'] += 1
            continue
        kind = 'X' if line in export.get(name, ()) else 'P' if line in provider.get(name, ()) else 'L'
        totals[name.split('/')[0], kind] += 1
        print(kind, f'{file}:{line}', text.strip(), sep='\t')
print(totals)
