"""Compare only final executable bytes. All sizes in bytes except pages and runs."""
from collections import Counter
from itertools import pairwise
import zlib

from flat import Image, PAGE, reserved
from revisions import DEVELOPMENT, EDITS, HISTORY, MODES, binary, place, report


def sizes(data):
    return Counter(full=len(data), compressed=len(zlib.compress(data, 6)) if data else 0)


def compare(old, new):
    if old.data == new.data:
        print('same B')
        return Counter()
    previous = old.pages()
    pages = new.pages()
    runs = []
    changed = bytearray()
    for i, page in enumerate(pages):
        if i >= len(previous) or previous[i] != page:
            changed.extend(page)
        elif runs and runs[-1][1] == i:
            runs[-1][1] += 1
        else:
            runs.append([i, i + 1])
    changed.extend(new.data[new.rx():])
    matched = sum(b - a for a, b in runs)
    longest = max((b - a for a, b in runs), default=0)
    assert len(changed) + matched * PAGE == len(new.data)
    cost = sizes(new.data)
    update = sizes(changed)
    whole = sum(reserved(len(img.data)) for img in (old, new))
    split = reserved(longest * PAGE) + sum(reserved(len(img.data) - longest * PAGE) for img in (old, new))
    cost.update(remaining=update['full'], deflated=update['compressed'], equal=matched,
                pages=len(pages), runs=len(runs), longest=longest, whole=whole, split=split)
    print(dict(cost), 'ranges', runs)
    return cost


def series(app, commits, mode, edits):
    def read(rev):
        return Image(binary(app + '.' + rev, mode).read_bytes())

    images = {}
    for rev in commits + list(edits):
        img = read(rev)
        images[rev] = img
        job = report.read_input(app + '.' + rev)
        pad = 0
        if mode == 'blocks':
            layout = place(job)
            pad = len(layout.code) - job.end
            order = list(job.funcs)
            for n, i in enumerate(order):
                name = job.identity[i][0]
                if name not in (b'std.text.truetype.be', b'sys.home.selectmachine', b'sketch.client.pick',
                                b'sys.home.revision.definition', b'sketch.client.sheet'):
                    continue
                end = min((n // 16 + 1) * 16, len(order))
                last = order[end - 1]
                stop = layout.positions[order[end]] if end < len(order) else len(layout.code)
                gap = stop - layout.positions[last] - len(job.funcs[last][0])
                print(app, rev, name.decode(), 'body', len(job.funcs[i][0]), 'gap', gap, 'next', stop)
        print(app, rev, mode, 'functions', len(job.funcs), 'code', job.end,
              'pad', pad, 'pool', len(job.text) - job.end, 'tail', len(img.data) - img.rx(),
              'pages', img.rx() // PAGE, dict(sizes(img.data)))

    totals = Counter()
    for a, b in pairwise(commits):
        print(app, mode, a, b, end=' ')
        cost = compare(images[a], images[b])
        longest = max(totals['longest'], cost['longest'])
        totals.update(cost)
        totals['longest'] = longest
    # One retained copy per distinct complete executable. A page may
    # match many earlier versions but only saves one copy per file.
    distinct = set(images[k].data for k in commits)
    seen = set()
    duplicates = 0
    for data in distinct:
        pages = set(enumerate(Image(data).pages()))
        duplicates += len(seen & pages)
        seen.update(pages)
    print('history', app, mode, 'distinct', len(distinct), 'bytes', sum(map(len, distinct)),
          'repeated', PAGE * duplicates, 'updates', dict(totals))
    if not edits:
        return
    base = commits[-1]
    for a, b in [(base, edit) for edit in edits] + [('add', base)]:
        print(app, mode, a, b, end=' ')
        compare(images[a], images[b])


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    for app, commits in HISTORY.items():
        for mode in MODES:
            series(app, commits, mode, EDITS)
            series(app, DEVELOPMENT[app], mode, ())
