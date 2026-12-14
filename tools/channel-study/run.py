"""Run isolated VMs, verify message counts, and report medians and ranges."""
from pathlib import Path
import itertools
import re
import statistics
import subprocess
import sys
import time

out = Path('_build/investigation')
cases = dict(ping=(1, 8), burst=(8, 8), choice=(1, 8), large=(1, 4000),
             bulk=(8, 4000), split=(2, 2048))
modes = ['local', 'forced', 'cross']


def run(mode, log):
    args = ['_build/vzrun', '_build/linux/Image', out / 'study.cpio',
            'console=hvc0 share=garden driver_async_probe=virtio-pci cellshare=2 -- '
            f'/garden/{out}/{mode}/app.bin', '2048', '4', f'share={Path.cwd()}',
            'disk=_build/store.img', 'incognito=1']
    with log.open('wb') as f:
        subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, check=True, timeout=60)
    return log.read_text(errors='replace')


def samples(mode, data):
    cpu_only = mode.startswith('cpu-')
    mode = mode.removeprefix('cpu-')
    assert 'study ok' in data and 'cell 0: exit 0:' in data, data[-800:]
    rows = re.findall(r'STUDY ([- 0-9]+)', data)
    results = re.findall(r'RESULT (\w+) ([0-9 ]+)', data)
    names = {'ping'} if cpu_only else set(cases)
    children = len(names) if mode == 'cross' else 0
    if not cpu_only and mode != 'cross':
        names.update(('empty', 'eight', 'held_empty', 'held_eight'))
    assert len(rows) == len(results) == len(names)
    assert {test for test, _ in results} == names
    assert len(re.findall(r'cell \d+: exit 0:', data)) == 1 + children
    for row, (test, numbers) in zip(rows, results):
        n, ticks, hz, *parts = map(int, numbers.split())
        live, bells, sends, size, creates, child, kernel, charge, refused = map(int, row.split())
        assert live == 1 + (mode == 'cross')
        if test in cases:
            batch, width = cases[test]
            expected = 0 if mode == 'local' else n * batch * 2
            assert not creates and (sends, size) == (expected, width * expected), (test, row)
            assert child == (expected // 2 if mode == 'cross' else 0)
            assert (bells == 0) == (mode == 'local'), (test, row)
            if test in ('burst', 'bulk'):
                n *= batch
        else:
            assert not sends and creates == (0 if mode == 'local' else n)
            if mode == 'forced' and test.startswith('held'):
                assert n == 1 and bells == 2 and charge > 0
            else:
                assert charge == 0 and bells == (0 if mode == 'local' else 4 * n)
        values = [ticks * 1e9 / hz / n, bells / n, kernel / n, charge, refused / n]
        values.extend(t * 1e9 / hz / n for t in parts)
        if cpu_only:
            reaped = list(map(int, re.findall(r'REAPED_NS (\d+)', data)))
            assert len(reaped) == live and reaped[-1] > 0
            values.extend([reaped[-1] / n, (reaped[-1] + kernel) / n])
        yield test, values


def idle():
    lines = subprocess.check_output(['iostat', '-c', '3', '-w', '1'], text=True).splitlines()
    return [int(line.split()[-4]) for line in lines[-2:]]


def series(directory, quiet):
    directory.mkdir(exist_ok=False)
    for i, order in enumerate(itertools.permutations(modes)):
        for mode in order:
            log = directory / f'{i}-{mode}.log'
            start = time.monotonic()
            while True:
                levels = idle()
                with (directory / 'idle.txt').open('a') as f:
                    print(log.name, *levels, file=f)
                if not quiet or min(levels) >= 85:
                    break
                if time.monotonic() - start > 180:
                    raise SystemExit('No quiet interval')
            print(log.name, 'idle', levels, flush=True)
            list(samples(mode, run(mode, log)))


def report(directory):
    print('ns/unit [min-max], bells, Bedrock CPU ns, share delta B, refused/unit, [create/drop or reaped/combined CPU ns]')
    for mode in modes:
        runs = [dict(samples(mode, f.read_text())) for f in sorted(directory.glob(f'*-{mode}.log'))]
        assert len(runs) == 6
        for test in runs[0]:
            cols = zip(*(r[test] for r in runs))
            print(mode, test, *(f'{statistics.median(c):.2f} [{min(c):.2f}-{max(c):.2f}]' for c in cols))


action = sys.argv[1]
if action in ('cpu', 'cpu-report'):
    modes = ['cpu-' + mode for mode in modes]
if action == 'smoke':
    for mode in sys.argv[2:] or modes:
        data = run(mode, out / (mode + '.log'))
        print(data[-1300:], flush=True)
        if mode in modes:
            list(samples(mode, data))
else:
    directory = out / sys.argv[2]
    if action in ('quiet', 'shared', 'cpu'):
        series(directory, action != 'shared')
    report(directory)
