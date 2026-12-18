"""Backing model for the complete binaries, including private tails and catalog."""
from collections import Counter, defaultdict
from hashlib import sha256
from pathlib import Path
from statistics import median
from timeit import repeat

from collect import OUT, FOUR, DESKTOP, SOLO, MODES
from check import checked, u64, slots, PAGE


def rounded(n, unit):
    if unit > PAGE and n >= 2**21:
        unit = 2**21
    return (n + unit - 1) // unit * unit


def groups(candidates, suffix):
    # One additional range per participant. Keep an entire cohort together.
    buckets = defaultdict(list)
    for i, c in enumerate(candidates):
        if c:
            buckets[c[-PAGE:] if suffix else c].append(i)
    result = []
    for key, ids in buckets.items():
        if len(ids) < 2:
            continue
        size = len(key)
        if suffix:
            while all(len(candidates[i]) >= size + PAGE for i in ids):
                row = [candidates[i][-size-PAGE:-size] for i in ids]
                if any(p != row[0] for p in row[1:]):
                    break
                size += PAGE
        result.append((size, ids))
    return result


def duplicates(images):
    # At most one copy per Image contributes to any one page match.
    counts = Counter()
    for b in images:
        counts.update(set(b[i:i+PAGE] for i in range(0, u64(b, 56) // PAGE * PAGE, PAGE)))
    return sum(n - 1 for n in counts.values())


def population(cases, labels):
    rows = [cases[k] for k in labels]
    before = Path('_build/system-assets').stat().st_size
    catalog = (OUT / ('both' if 'icon' in labels else 'blob')).stat().st_size
    candidates = [r[3] for r in rows]
    print('population', *labels)
    for j, name in enumerate(MODES):
        images = list(dict.fromkeys(r[j] for r in rows))
        ids = set(k for b in images for k in slots(b) if (OUT / k.hex()).exists())
        extra = sum((OUT / k.hex()).stat().st_size + 40 for k in ids)
        users = sum(bool(slots(b)) for b in images)
        print(name, 'files', sum(map(len, images)), 'duplicate pages', duplicates(images),
              'tail copies', sum(len(b) - u64(b, 56) // PAGE * PAGE for b in images),
              'slots', sum(len(slots(b)) for b in images), 'users', users, 'selected', extra)
    for unit in (PAGE, 65536):
        def cost(n):
            return rounded(n, unit)
        flat = sum(cost(len(b)) for b in set(r[0] for r in rows))
        order = list(dict.fromkeys(r[1] for r in rows))
        assert len(order) == len(rows)
        blob = sum(cost(len(b)) for b in set(r[2] for r in rows))
        print(unit, 'base', flat, 'ordered no match', flat - sum(cost(len(b)) for b in order),
              'blob all', flat - blob - cost(catalog) + cost(before),
              'blob selected', flat - blob - cost(before + extra) + cost(before))
        for suffix in (False, True):
            matched = groups(candidates, suffix)
            sizes = [len(b) for b in order]
            shared = overhead = 0
            for n, ids in matched:
                shared += cost(n)
                for i in ids:
                    sizes[i] -= n
                    overhead += 128
            print('suffix' if suffix else 'whole', [(n // PAGE, ids) for n, ids in matched],
                  'saved', flat - sum(map(cost, sizes)) - shared - overhead)
    if labels == DESKTOP:
        for suffix in (False, True):
            # Fresh bytes objects each pass. No cached dictionary hash across probes.
            def probe():
                return groups([memoryview(c).tobytes() for c in candidates], suffix)
            times = [round(t * 1000, 2) for t in repeat(probe, number=1000, repeat=7)]
            print('probe us', suffix, min(times), median(times), max(times))


if __name__ == '__main__':
    cases = checked()
    four = [cases[k][3] for k in FOUR]
    n = next(i for i, column in enumerate(zip(*(reversed(c) for c in four))) if len(set(column)) > 1)
    print('common trailing bytes', n, sha256(four[0][-(n // PAGE * PAGE):]).hexdigest())
    for mode in range(3):
        print(MODES[mode], sha256(b''.join(row[mode] for row in cases.values())).hexdigest())
    for labels in (FOUR, DESKTOP, SOLO, ('sketch',), ('sketch', 'sys.home'), ('sketch', 'local'),
                   ('sketch', 'icon'), ('sketch', 'wide'), ('sketch', 'local', 'icon'),
                   ('sketch', 'sys.compositor', 'sys.gpu')):
        population(cases, labels)
