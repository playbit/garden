"""Decode the two outputs of run.py, using the pinned N7 object format."""
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median
import json
import random
import re
import struct
import sys
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import native

OUT = Path('_build/size')


def account(app, tag):
    prefix = app + '.' + tag
    flat = (OUT / (prefix + '.bin')).read_bytes()
    counts, objects, symbols = Counter(), Counter(), Counter()
    manifest = Path('_build/native/linker')
    files = (manifest / 'objects').read_text().splitlines()
    files += ['generated'] + (manifest / 'support').read_text().splitlines()
    lines = (OUT / (prefix + '.map')).read_text().splitlines()[1:]
    first, = [int(s.split()[0], 16) for s in lines if s.endswith(' __binary_start = .')]
    end = first
    for line in lines:
        fields = line.split(None, 4)
        if len(fields) < 5:
            continue
        address, _, size, _, name = fields
        address, size = int(address, 16), int(size, 16)
        if name == '__bss_end = .':
            bss = address - first - len(flat)
        if ':(' not in name or not size or address < first or address >= first + len(flat):
            continue
        obj, section = name[:-1].split(':(')
        assert end <= address
        end = address + size
        if section.startswith('.text'):
            if tag != 'c':
                obj = files[int(Path(obj).stem)]
            if tag == 'c' and obj.endswith('.control.o'):
                key = 'unit'
                symbols[section[6:]] += size
            elif obj == 'generated':
                key = 'unit'
            else:
                key = 'helpers' if obj in files[files.index('generated') + 1:] else 'cell'
                if section == '.text._start':
                    counts['header'] += 64
                    size -= 64
                objects[obj] += size
                if section.startswith('.text.app_print'):
                    symbols['app_print'] += size
        elif section.startswith('.rodata'):
            key = 'ro'
        elif section.startswith('.data'):
            key = 'rw'
        else:
            assert section in ('.garden.assets', '.garden.program'), name
            key = section[8:]
        counts[key] += size
    counts['pad'] = len(flat) - sum(counts.values())
    assert counts['pad'] >= 0 and counts['header'] == 64 and counts['program'] == 140
    if tag != 'c':
        funcs, names, text, code = functions(prefix, flat)
        assert counts['unit'] == len(text)
        counts['unit'] = code
        counts['pool'] = len(text) - code
        print('app_print text', symbols['app_print'])
    else:
        source = (Path('_build/native/suite') / (app + '.control.c')).read_text()
        for name, body in re.findall(r'static void (co_\w+)\(struct g_co\* co\) \{(.*?)\n\}', source, re.S):
            hits = Counter(re.findall(r'G_FAIL\("([^"]*)"', body))
            print(name, 'case labels', len(re.findall(r'case \d+:;', body)), 'failures',
                  sum(hits.values()), hits.most_common(1))
        print('C symbols', symbols.most_common(6), 'co_', sum(n for k,n in symbols.items() if k.startswith('co_')))
    shared, = struct.unpack_from('<Q', flat, 56)
    blocks, = struct.unpack_from('<Q', flat, 8)
    print(prefix, len(flat), dict(counts), 'bss span', bss, 'blocks', blocks,
          'RX pages', shared // 4096, 'zlib', len(zlib.compress(flat, 9)))
    print('support', objects.most_common(8))
    return flat


def functions(prefix, flat):
    nm = (OUT / (prefix + '.nm')).read_text().splitlines()
    symbols = {name: int(address, 16) for address, _, _, name in map(str.split, nm)}
    start = symbols['cell_main'] - symbols['__binary_start']
    return native.read_functions((OUT / (prefix + '.o')).read_bytes(), flat, start)


RET = 0xd65f03c0


def target(pc, word):
    if word >> 26 == 5:
        return pc + (word & 0x1ffffff) - (word & 0x2000000)
    if word >> 24 in (0x54, 0xb4):
        return pc + (word >> 5 & 0x3ffff) - (word >> 5 & 0x40000)
    return None


def verify(words, after, refs, edges, shift, share):
    # Work in instruction indices. Recover the exact epilogue length from
    # the number of deleted words and check the bytes at every replaced exit.
    result = struct.unpack('<%dI' % (len(after)//4), after)
    exits = [j for j, word in enumerate(words) if word == RET]
    assert result.count(RET) == (min(1, len(exits)) if share else len(exits))
    removed = len(words) - len(result)
    if len(exits) < 2 or not share:
        assert words == result
        width = 0
    else:
        width, rem = divmod(removed, len(exits)-1)
        assert not rem and width >= 3
    mapping = {}
    redirects = {j-width for j in exits[1:]} if share else set()
    a = b = 0
    while a < len(words):
        mapping[a] = b
        if a in redirects:
            start = exits[0]-width
            assert words[a:a+width+1] == words[start:exits[0]+1]
            assert result[b] >> 26 == 5 and target(b, result[b]) == start
            a += width
        a += 1
        b += 1
    assert b == len(result)
    for a, b in mapping.items():
        if a in redirects:
            continue
        dst = target(a, words[a])
        if dst is None:
            assert words[a] == result[b]
        else:
            mask = 0xfc000000 if words[a] >> 26 == 5 else 0xff00001f
            assert words[a] & mask == result[b] & mask
            assert target(b, result[b]) == mapping[dst]
    # Only pool addresses move relative to the generated section.
    assert refs == [(4*mapping[p//4], k, s, v-shift if s == 3 else v) for p,k,s,v in edges]
    return len(exits)


def samples(path):
    groups = defaultdict(lambda: defaultdict(dict))
    for line in path.read_text().splitlines():
        if not line.startswith('{'):
            continue
        row = json.loads(line)
        sample = row['sample']
        if sample == 0:
            continue

        def record(metric, value):
            pair = groups[metric][sample]
            assert row['tag'] not in pair
            pair[row['tag']] = value

        if 'ticks' in row:
            record('Sketch ms', 1000 * row['ticks'] / row['hz'])
            record('Home ms', row['home_ns'] / 1e6)
        elif 'app' in row:
            record(row['app'] + ' compile ms', row['ns'] / 1e6)
        elif 'sync' in row:
            for key in ('sync', 'batch'):
                record(key + ' ns/op', row[key])
        else:
            for data in row['lines']:
                words = data.split()
                if words[0] == 'returns':
                    record('ns/call', 100*int(words[1])/int(words[2]))
                else:
                    assert words[1] == '8388608'
                    record('QUIC ' + words[7].rstrip(','), int(words[4])/1000)

    def change(pairs):
        a, b = zip(*pairs)
        return 100 * (median(b) / median(a) - 1)

    for metric, rows in groups.items():
        n = len(rows)
        assert n >= 10 and n % 2 == 0
        pairs = [(rows[i]['base'], rows[i]['one']) for i in range(1, n + 1)]
        for tag, values in zip(('base', 'one'), zip(*pairs)):
            print(metric, tag, n, 'median, min, max', *[round(f(values), 4) for f in (median, min, max)])
        # Bootstrap whole pairs so drift across the run affects both arms together.
        rng = random.Random(460)
        estimates = sorted(change(rng.choices(pairs, k=n)) for _ in range(10000))
        print(metric, 'median paired change', median(b-a for a, b in pairs),
              'change in medians (%)', change(pairs), '95% interval', estimates[249], estimates[9749],
              'by order', change(pairs[::2]), change(pairs[1::2]))


def unreachable(words, stops):
    todo = [0]
    seen = set()
    while todo:
        j = todo.pop()
        if j in seen:
            continue
        seen.add(j)
        word = words[j]
        dst = target(j, word)
        if dst is not None:
            todo.append(dst)
        if word >> 26 != 5 and word not in (RET, 0xd4200000) and j not in stops:
            todo.append(j + 1)
    return 4 * (len(words) - len(seen))


def inspect(app, flat, one):
    funcs, names, text, end = functions(app + '.base', flat)
    new, other, pool, tail = functions(app + '.one', one)
    assert names == other and funcs.keys() == new.keys() and text[end:] == pool[tail:]
    ids = [s.split() for s in (OUT / (app + '.ids')).read_text().splitlines()]
    by_name = defaultdict(list)
    instances = defaultdict(list)
    seen = set()
    normalized = set()
    live = set()
    todo = [names.index(b'cell_main')]
    while todo:
        i = todo.pop()
        if i not in live:
            live.add(i)
            todo.extend(s for _, _, s, _ in funcs[i][1] if s in funcs)
    c = Counter()
    reasons, calls, savings = Counter(), Counter(), Counter()
    for i, (raw, edges) in funcs.items():
        _, label, plan, relative, digest = ids[0 if names[i] == b'cell_main' else int(names[i][1:]) - 1]
        by_name[label].append(len(raw))
        instances[label, digest].append(len(raw))
        if label.startswith('print'):
            c['G_print'] += len(raw)
        if label == 'std.wgpu.put':
            c['put'] += len(raw)
        key = raw, tuple(edges)
        if key in seen:
            c['repeat'] += len(raw)
        seen.add(key)
        # Only relax the pool position of a recognized diagnostic name.
        # Keep the actual string, function IDs, slots and other addends.
        key = raw, tuple((p, k, s, native.diagnostic(raw, edges, names, text, end, p, k, s, a) or a)
                         for p, k, s, a in edges)
        if key in normalized:
            c['repeat_by_name'] += len(raw)
            if label == 'std.wgpu.put':
                c['put_repeat'] += len(raw)
        normalized.add(key)
        if i not in live:
            c['orphan'] += len(raw)
        words = struct.unpack('<%dI' % (len(raw)//4), raw)
        stops = {p//4 for p, k, s, a in edges if k == 283 and names[s] == b'app_exit'}
        c['dead'] += unreachable(words, stops)
        branches = Counter(target(j, w) for j, w in enumerate(words) if target(j, w) is not None)
        for p, k, s, a in edges:
            if k != 283 or s in funcs:
                continue
            calls[names[s]] += 1
            if names[s] == b'app_failure':
                j = p // 4
                assert words[j+1] == 0xd4200000
                extra = 2 if words[j-1] == 0x91000084 else 0
                mov = words[j-1-extra]
                assert mov & 0xffe0001f == 0xd2800003
                assert words[j-5-extra] == 0x90000000
                reason = mov >> 5 & 65535
                reasons[reason] += 1
                if reason in (6, 7):
                    c['bounds_sites'] += 1
                    c['bounds_edges'] += branches[j-5-extra]
                c['diagnostic'] += 28 + 4*extra
        # The frame record ends at SP + frame. Only outgoing stack
        # arguments (write only), incoming arguments (above frame),
        # spills and saves use the SP-relative word encoding directly.
        frame = 0
        j = 0
        while words[j] & 0xff8003ff == 0xd10003ff:
            frame += ((words[j] >> 10) & 4095) << (12 if words[j] & 0x400000 else 0)
            j += 1
        assert frame
        # FP is set after the last store of the prologue. Large frames
        # can use a second ADD with x29 as its own base.
        while words[j] & 0xff8003ff != 0x910003fd:
            j += 1
        j += 1
        if words[j] & 0xff8003ff == 0x910003bd:
            j += 1
        c['entry'] += 4*j
        if frame == 16 and not any(k == 283 for _, k, _, _ in edges):
            c['bare_leaf'] += 1
        # Each saved register has its own location, never used for spills.
        saved = {8*((w >> 10) & 4095) for w in words[:j] if w & 0xffc003e0 == 0xf90003e0}
        accesses = defaultdict(list)
        for word in words[j:]:
            if word & 0xff8003e0 == 0xf90003e0:
                offset = 8 * ((word >> 10) & 4095)
                if offset < frame and offset not in saved:
                    accesses[offset].append(word)
        # Outgoing slots are only written. Count reads and writes to
        # all read slots, leaving dead stores out of the spill floor.
        for ops in accesses.values():
            if any(w & 0x400000 for w in ops):
                c['spill_min'] += len(ops)*4
        share = frame > 16
        returns = verify(words, *new[i], edges, end-tail, share)
        c['returns'] += returns
        # Entry and exit share the same frame words. The exit replaces
        # FP establishment (one or two words) with RET.
        fp = 2 if (frame - 16) > 4095 and (frame - 16) % 4096 else 1
        c['exits'] += 4 * returns * (j + 1 - fp)
        c['no_BL'] += not any(k == 283 for _, k, _, _ in edges)
        after = new[i][0]
        delta = len(raw) - len(after)
        assert (delta > 0) == (returns > 1 and share) and delta >= 0
        if delta:
            assert delta == 4 * (returns - 1) * (j - fp)
            savings[label] += delta
            c['redirects'] += returns - 1
            c['changed'] += 1
    many = {name: sizes for name, sizes in by_name.items() if len(sizes) > 1}
    print(app, len(funcs), 'functions', dict(c), 'reasons', reasons.most_common(8))
    print('repeated definitions', len(many), sum(map(len, many.values())),
          sum(map(sum, many.values())), 'orphans', len(funcs)-len(live))
    copies = [v for v in instances.values() if len(v) > 1]
    print('put hashes', sum(name == 'std.wgpu.put' for name, digest in instances))
    print('same name and digest', len(copies), sum(map(len, copies)), sum(map(sum, copies)))
    print('named bodies', {name: by_name[name] for name in ('sys.desktop.own', 'std.scene.host.tell')})
    print('SDK print calls', {k:v for k,v in calls.items() if k.startswith(b'app_print')})
    print('SDK calls', calls.most_common(10), 'largest wins', savings.most_common(5))
    print('largest definitions', sorted(((sum(v), k) for k,v in by_name.items()), reverse=True)[:6])


if __name__ == '__main__':
    if not __debug__:
        raise SystemExit('Enable Python assertions')
    for log in sys.argv[1:]:
        samples(Path(log))
    for path in sorted(OUT.glob('*.base.o')):
        app = path.name.removesuffix('.base.o')
        account(app, 'c')
        inspect(app, account(app, 'base'), account(app, 'one'))

    for tag in ('base', 'one'):
        desktop = [(OUT / f'{app}.{tag}.bin').read_bytes()
                   for app in ('sys.home', 'sys.gateway', 'sys.gpu', 'sketch')]
        print('desktop', tag, 'flat', sum(map(len, desktop)),
              'pages', sum((len(b)+4095)//4096 for b in desktop),
              'zlib', sum(len(zlib.compress(b, 9)) for b in desktop))

    # Reuse the existing static Text model. Credit no sharing in the
    # measured totals. The model's inputs differ only by the return change.
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'groups'))
    import report
    report.OUT = OUT
    for tag in ('base', 'one'):
        pair = []
        for app in ('sketch', 'sys.home'):
            label = app + '.' + tag
            (OUT / (label + '.ids')).write_bytes((OUT / (app + '.ids')).read_bytes())
            pair.append(report.choose(label))
        report.compare(tag, pair)
