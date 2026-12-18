"""Make complete flat binaries. Layout records stay in this process."""
from collections import Counter
from dataclasses import dataclass
from hashlib import sha256
from pathlib import Path
import struct

import relocate
import report
from collect import DESKTOP, OUT, SERVICES, WORLD, linker, test
from report import PAGE, rounded

MODES = ('stock', 'closed', 'direct', 'packed', 'padded')
CLIENTS = tuple(k for k in DESKTOP if k not in SERVICES)
EDITS = ('local', 'sketch.changed', 'sys.home.changed')
BENCH = ('bench', 'bench.changed')


def binary(label, mode):
    return OUT / ((label if mode == 'stock' else label + '.' + mode) + '.bin')


def objects(name):
    return [Path(p).read_bytes() for p in (linker.DIR / name).read_text().splitlines()]


@dataclass
class Image:
    data: bytes
    start: int = 0
    length: int = 0

    def rx(self):
        return struct.unpack_from('<Q', self.data, 56)[0] // PAGE * PAGE

    def candidate(self):
        return self.data[self.start:self.start + self.length]

    def pages(self):
        return [self.data[i:i + PAGE] for i in range(0, self.rx(), PAGE)]


def verify(job, layout, data, table, target, page):
    flags, = struct.unpack_from('<I', job.flat, 4)
    # This population uses scalar flags and no namespace access table.
    assert flags <= 3
    linker.verify(data, table, target, page, flags)
    assert data[-140:] == job.flat[-140:]
    if flags & 2:
        count, = struct.unpack_from('<Q', data, len(data) - 148)
        tail = 140 + 16 + count * 32
        assert 1 <= count <= 60 and data[-tail:] == job.flat[-tail:]
    return relocate.verify(job, layout, data, {k.encode(): v for k, v in table.items()})


def link(label, sdk, support, page):
    job = report.read_input(label)
    results = {'stock': Image(job.flat)}
    roots = report.TEXT if report.select(job, report.TEXT) else report.FONT
    if not report.select(job, roots):
        assert label in SERVICES
        return dict.fromkeys(MODES, results['stock'])
    target = (test.BUILD / 'target.bin').read_bytes()
    for mode in MODES[1:]:
        layout = relocate.place(job, roots, mode)
        obj = relocate.rewrite(job, layout)
        data, table = linker.control(sdk + [obj] + support, page, False)
        counts = verify(job, layout, data, table, target, page)
        start = table['cell_main'][0] - linker.BASE + layout.begin
        length = (layout.stop - layout.begin) // PAGE * PAGE
        image = Image(data, start, length)
        assert start + length <= image.rx()
        if layout.stubs:
            assert min(layout.stubs.values()) == layout.begin - 24
            assert any(p < layout.begin - 24 and p + len(job.funcs[i][0]) > layout.begin - PAGE
                       for i, p in layout.positions.items())
        results[mode] = image
        binary(label, mode).write_bytes(data)
        copied = sum(map(len, layout.pool))
        pad = len(layout.code) - job.end - copied - 4 * len(layout.stubs)
        print(label, mode, len(data), 'growth', len(data) - len(job.flat), 'names', copied,
              'pad', pad, 'at', start, 'pages', length // PAGE, 'tail', len(data) - image.rx(),
              sha256(data).hexdigest()[:12], sha256(image.candidate()).hexdigest()[:12], dict(counts))
    return results


def reserved(n):
    span = rounded(n, 65536)
    return span if span < 2097152 else rounded(span, 2097152)


def population(label, jobs):
    for mode in MODES:
        images = list({job[mode].data: job[mode] for job in jobs}.values())
        candidates = Counter(image.candidate() for image in images if image.length)
        duplicate = sum((n - 1) * len(key) for key, n in candidates.items())
        files = sum(len(i.data) for i in images)
        pages = sum(rounded(len(i.data)) for i in images)
        charge = sum(reserved(len(i.data)) for i in images)
        # The file is retained once, but each start gets its own tail.
        tails = sum(len(job[mode].data) - job[mode].rx() for job in jobs)
        # Two private pieces around one matching middle. Only split on
        # a hit. Compare keeping both private pieces in one allocation.
        separate = together = sum(reserved(len(k)) for k, n in candidates.items() if n > 1)
        seen = set()
        matches = 0
        for image in images:
            size = len(image.data)
            key = image.candidate()
            if key and candidates[key] > 1:
                together += reserved(size - image.length)
                separate += reserved(image.start) + reserved(size - image.start - image.length)
            else:
                together += reserved(size)
                separate += reserved(size)
            current = set(image.pages())
            matches += len(seen & current)
            seen.update(current)
        print(label, mode, 'file', files, 'tails', tails, 'backing', pages, 'common pages',
              duplicate // PAGE, 'net', pages - duplicate, 'all matches', matches,
              'reserved', charge, together, separate)


def revisions(label, old, new):
    # A callee can grow into padding and leave private code unmoved.
    # Report same-offset matches separately from the selected group.
    for mode in MODES:
        run = longest = count = 0
        for a, b in zip(old[mode].pages(), new[mode].pages()):
            run = run + 1 if a == b else 0
            longest = max(longest, run)
            count += a == b
        print(label, mode, 'equal pages', count, 'longest run', longest)


def main():
    sdk, support = objects('objects'), objects('support')
    page = (linker.DIR / 'runtime.bin').read_bytes()
    jobs = {k: link(k, sdk, support, page) for k in (*DESKTOP, WORLD, *EDITS, *BENCH)}
    for mode in ('packed', 'padded'):
        old = jobs['sketch'][mode].candidate()
        new = jobs['sketch.changed'][mode].candidate()
        assert old and new and old != new
        assert all(jobs[k][mode].candidate() == old for k in (*CLIENTS, 'local', 'bench'))
        assert all(jobs[k][mode].candidate() == new for k in ('sys.home.changed', 'bench.changed'))
    for label in ('sketch', 'sys.home'):
        revisions(label, jobs[label], jobs[label + '.changed'])
    idle = (*SERVICES, 'sys.home', 'sys.compositor')
    cases = {'pair': ('sketch', 'sys.home'), 'idle': idle, 'work': (*idle, 'sketch'),
             'desktop': DESKTOP, 'display': (WORLD, 'sys.gpu'), 'twice': ('sketch', 'sketch'),
             'local': ('sketch', 'local'), 'reader': ('sketch', 'sketch.changed'),
             'three': ('sketch', 'local', 'sketch.changed'),
             'both': ('sketch', 'sys.home', 'sketch.changed', 'sys.home.changed')}
    for label, labels in cases.items():
        population(label, [jobs[k] for k in labels])


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    main()
