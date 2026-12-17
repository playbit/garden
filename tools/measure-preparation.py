"""Run from the checkout root after gmake and gmake _build/measure-preparation."""
from concurrent.futures import ProcessPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import resource
import shutil
import signal
import subprocess
import tempfile
import time


def cpu():
    r = resource.getrusage(resource.RUSAGE_CHILDREN)
    return r.ru_utime + r.ru_stime


def compile_unit(task):
    work, recipe, p, deadline = task
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        start, before = time.monotonic(), cpu()
        if start >= deadline:
            raise TimeoutError('backend budget exhausted')
        command = ['_build/app-backend', '--direct', work / recipe,
                   work / 'units' / (p + '.c'), tmp]
        # Stop the compiler and linker as well as the SDK driver on timeout.
        with subprocess.Popen(command, start_new_session=True, stderr=subprocess.PIPE) as child:
            try:
                _, errors = child.communicate(timeout=min(300, deadline - start))
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                raise
            if child.returncode:
                raise RuntimeError(p, errors.decode(errors='replace'))
        elapsed, used = time.monotonic() - start, cpu() - before
        binary = (Path(tmp) / 'app.bin').read_bytes()
        return p, (used, elapsed, len(binary), hashlib.sha256(binary).hexdigest())


def backend(work, recipe, codes, deadline):
    if len(codes) > 64:
        raise ValueError('too many jobs')
    record = Path('_build/app.env').read_text()
    if recipe == 'apple':
        record, count = re.subn("^APP_CC='[^ ]+ ", "APP_CC='/usr/bin/clang ", record, flags=re.M)
        assert count == 1 and record != Path('_build/app.env').read_text()
    (work / recipe).write_text(record)
    start = time.monotonic()
    order = sorted(codes, key=lambda p: (work / 'units' / (p + '.c')).stat().st_size, reverse=True)
    tasks = [(work, recipe, p, deadline) for p in order]
    costs = {}
    with ProcessPoolExecutor(4) as pool:
        for p, result in pool.map(compile_unit, tasks):
            costs[p] = result
            if len(costs) % 10 == 0:
                print(recipe, len(costs), round(time.monotonic() - start, 1), flush=True)
    print(recipe, len(costs), 'batch seconds', time.monotonic() - start, flush=True)
    return costs


def read_entries(lines):
    return {r[1]: (r[2], r[3], r[5:]) for r in map(str.split, lines) if r[0] == 'entry'}


def closure(entries, roots):
    todo = list(roots)
    seen = set()
    while todo:
        name = todo.pop()
        if name not in seen:
            seen.add(name)
            todo.extend(entries[name][2])
    return {entries[name][1] for name in seen}


desktop = 'sys.garden.main'
hello = 'tests.hello.main'
clicker = 'tests.clicker.main'
spawn = 'tests.prog_spawn.main'
new = 'tests.ahead.main'
workload = [
    ('base', [desktop, hello, spawn, clicker]),
    ('comment', [clicker]),
    ('library', [desktop, clicker]),
    ('app', [spawn]),
    ('new', [new, new]),
    ('broken', [hello, new]),
    ('apple', [desktop, hello, new]),
]


def strata(work, codes):
    groups = {}
    for p in codes:
        n = (work / 'units' / (p + '.c')).stat().st_size
        groups.setdefault(max(0, n.bit_length() - 18), []).append(p)
    return [sorted(groups[k]) for k in sorted(groups)]


def sample(work, codes, required):
    chosen = set(required)
    for group in strata(work, codes - required):
        limit = 6 if (work / 'units' / (group[0] + '.c')).stat().st_size < 2**20 else 2
        chosen.update(group[:limit])
    return chosen


kind = 'fn kind m Msg -> opt MessageKind = if m.len < 4 then None else decode MessageKind m[0..4]'
edits = {
    'comment': ('std.scene', '-- Read the tag.\n' + kind),
    'library': ('std.scene', '-- Read the tag.\n' + kind.replace('< 4', '<= 3')),
    'app': ('tests.prog_writer', 'fn main out wchan int = { assert count >= 0\n try send out count }'),
    'new': ('tests.ahead', 'fn main = { write "ready\\n" }'),
    'broken': ('tests.ahead', 'fn broken = { assert 42 }'),
}


def snapshot(work, stage, previous):
    def graph(*args, text=''):
        return subprocess.check_output(['_build/lang', 'graph', work / 'store', *args],
                                       text=True, input=text, timeout=60).strip()

    if stage == 'base':
        graph('open', 'main', 'edit')
        shutil.copytree('src', work / 'src', ignore=shutil.ignore_patterns('.base'))
        graph('import', 'edit', work / 'src')
    else:
        namespace, body = edits[stage]
        graph('put', 'edit', namespace, text=body + '\n')
    graph('commit', 'edit', stage)
    root = graph('hash', 'main')
    remaining = (1 << 30) - sum(path.stat().st_size for path in (work / 'units').iterdir())
    start, before = time.monotonic(), cpu()
    output = subprocess.check_output(
        ['_build/measure-preparation', work / 'store', work / 'units', str(remaining)],
        input='\n'.join(h for h, _, _ in previous.values()), text=True, timeout=180)
    print(stage, root, 'scan CPU/wall', round(cpu() - before, 3), round(time.monotonic() - start, 3))
    lines = output.splitlines()
    entries = read_entries(lines)
    for line in lines:
        fields = line.split()
        if fields[0] == 'same':
            _, name, h = fields
            assert previous[name][0] == h
            entries[name] = previous[name]
        elif fields[0] == 'error':
            print(line)
            assert stage == 'broken' and fields[1] == 'tests.ahead.broken'
    changed = {n for n in entries if n in previous and previous[n][0] != entries[n][0]}
    invalid = {n for n in changed if previous[n][1] != entries[n][1]}
    if stage == 'base':
        print('zero args', sum(line.split()[4] == '0' for line in lines if line.startswith('entry ')))
    print(lines[-1], 'entries', len(entries), 'main', sum(n.endswith('.main') for n in entries),
          'P', len({e[1] for e in entries.values()}), 'changed H/P', len(changed), len(invalid),
          'refused', sum(line.startswith('refused ') for line in lines), flush=True)
    assert previous.keys() <= entries.keys()
    if stage == 'comment':
        assert clicker in changed and invalid == {'sys.home.drawings.main'}
    if stage == 'library':
        assert clicker in invalid
    if stage == 'app':
        assert invalid == {spawn, 'tests.prog_writer.main'}
    if stage == 'broken':
        assert 'error tests.ahead.broken ' in output and entries == previous
        assert graph('hash', 'main', new).split()[1] == entries[new][1]
    return entries


def replay(trees):
    # A launch requests a prepared closure. All idle work finishes before
    # the next launch. Retain old bindings through the end for rollback.
    jobs = {}
    for policy in ['demand', 'selected', 'all']:
        prior = {hello}
        built, used, blocked = set(), set(), set()
        for stage, requests in workload:
            entries = trees[stage]
            recipe = 'apple' if stage == 'apple' else 'speed'
            ahead = set()
            if policy == 'all':
                ahead = {e[1] for e in entries.values()}
            elif policy == 'selected':
                ahead = closure(entries, prior | {desktop})
            idle = {(recipe, p) for p in ahead} - built
            built.update(idle)
            misses = []
            for root in requests:
                demand = {(recipe, p) for p in closure(entries, [root])}
                misses.append(len(demand - built))
                blocked.update(demand - built)
                built.update(demand)
                used.update(demand)
                prior.add(root)
            print(policy, stage, 'ahead', len(idle), 'misses', misses, 'retained', len(built))
        jobs[policy] = built
        print(policy, 'used', len(used), 'unused', len(built - used), 'blocking', len(blocked))
        jobs[policy + '-blocking'] = blocked
    return jobs


def compare(work, trees, jobs, deadline):
    from statistics import mean, variance
    from math import sqrt

    # Price each shared job once. Measure the entire selected set. Estimate
    # only the remainder of the sweep, with separate strata for invalidations.
    costs = {}
    totals = [0.] * 3
    base = {e[1] for e in trees['base'].values()}
    original = {p for recipe, p in jobs['all'] if recipe == 'speed'}
    alternate = {p for recipe, p in jobs['all'] if recipe == 'apple'}
    for recipe, codes in [('speed', base), ('speed', original - base), ('apple', alternate)]:
        variances = [0.] * 3
        required = {p for p in codes if (recipe, p) in jobs['selected']}
        observed = backend(work, recipe, sample(work, codes, required), deadline)
        costs.update({(recipe, p): row for p, row in observed.items()})
        print(recipe, len(codes), 'jobs, sample sums CPU/wall/bytes',
              [sum(v[i] for v in observed.values()) for i in range(3)])
        estimate = [sum(observed[p][i] for p in required) for i in range(3)]
        for group in strata(work, codes - required):
            rows = [observed[p] for p in group if p in observed]
            n, m = len(group), len(rows)
            print('stratum', n, m)
            for i in range(3):
                values = [row[i] for row in rows]
                estimate[i] += n * mean(values)
                if m < n:
                    variances[i] += n * (n - m) * variance(values) / m
        print('estimate CPU/wall/bytes', estimate, 'sampling SE', list(map(sqrt, variances)))
        totals = [a + b for a, b in zip(totals, estimate)]
    print('all estimate', totals)
    jobs['unused-selected'] = jobs['selected'] - jobs['demand']
    for policy, keys in jobs.items():
        if policy == 'all':
            continue
        result = [sum(costs[k][i] for k in keys) for i in range(3)]
        print(policy, len(keys), 'CPU/wall/bytes', result)
    print('distinct B', len({row[3] for row in costs.values()}), 'of', len(costs))


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir='_build') as directory:
        work = Path(directory)
        (work / 'units').mkdir()
        trees = {}
        entries = {}
        for stage in ['base', *edits]:
            entries = snapshot(work, stage, entries)
            trees[stage] = entries
        trees['apple'] = entries
        compare(work, trees, replay(trees), time.monotonic() + 1200)
