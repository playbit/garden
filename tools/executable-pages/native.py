"""Compare native G test outputs before and after placement.

Run in _build/native/suite with assertions enabled. See
docs/measurements/native-shared-code.md for assumptions and reproduction.
"""
from collections import Counter, defaultdict
from functools import lru_cache
from hashlib import sha256
from pathlib import Path
import struct


def read_functions(obj, binary, start):
    assert struct.unpack_from('<Q', obj, 40)[0] == 64
    assert obj[:6] == b'\x7fELF\x02\x01'

    def section(index):
        pos, size = struct.unpack_from('<QQ', obj, 64 + index * 64 + 24)
        return obj[pos:pos + size]

    text = section(1)
    relocs = list(struct.iter_unpack('<QQq', section(2)))
    symbols = list(struct.iter_unpack('<IBBHQQ', section(3)))
    strings = section(4)

    def symbol(i):
        pos = symbols[i][0]
        return strings[pos:strings.index(b'\0', pos)]

    funcs = {}
    j = end = 0
    for i, (_, kind, _, sec, pos, size) in enumerate(symbols):
        if kind != 18 or sec != 1:  # STB_GLOBAL | STT_FUNC in .text
            continue
        assert pos == end
        end = pos + size
        edges = []
        while j < len(relocs) and relocs[j][0] < end:
            site, info, addend = relocs[j]
            assert pos <= site < end and (info & 0xffffffff) in (275, 277, 283)
            edges.append((site - pos, info & 0xffffffff, info >> 32, addend))
            j += 1
        raw = text[pos:end]
        final = binary[start + pos:start + end]
        if not edges:
            assert raw == final
        funcs[i] = raw, edges
    for _, edges in funcs.values():
        for _, k, s, a in edges:
            if k == 283:
                assert a == 0 and (s in funcs or symbols[s][3] == 0)
    assert j == len(relocs) and end == symbols[2][4] and symbol(2) == b'$d'
    assert text[end:] == binary[start + end:start + len(text)]

    return funcs, [symbol(i) for i in range(len(symbols))], text, end


def diagnostic(raw, edges, names, text, end, p, k, s, a):
    # Accept only the short app_failure sequence in arm64.g. Its
    # ADRP/ADD loads a name into x0 and MOVZ puts its length in x1.
    # Skip globals, function addresses and all other literal uses.
    if s != 3:
        return None
    x = p if k == 275 else p - 4
    if x < 0 or x + 24 > len(raw):
        return None
    ins = struct.unpack_from('<6I', raw, x)
    if ins[:2] != (0x90000000, 0x91000000) or ins[2] & 0xffe0001f != 0xd2800001:
        return None
    if not any(q == x + 20 and kind == 283 and names[idx] == b'app_failure'
               for q, kind, idx, _ in edges):
        return None
    n = (ins[2] >> 5) & 65535
    assert 0 < n <= 255 and end <= a <= len(text) - n
    return text[a:a + n]


def analyze(name):
    prefix = 'src.' + name + '.main.'
    obj = Path(prefix + 'o').read_bytes()
    binary = Path(prefix + 'bin').read_bytes()
    lines = Path(prefix + 'map').read_text().splitlines()
    print(name, 'object', sha256(obj).hexdigest(), 'binary', sha256(binary).hexdigest())

    def address(label):
        for line in lines:
            if line.endswith(' ' + label):
                return int(line.split()[0], 16)
        raise ValueError(f'{prefix}map: missing {label}')

    start = address('cell_main') - address('__binary_start = .')
    shared = struct.unpack_from('<Q', binary, 56)[0]
    assert 0 < start < shared <= len(binary)
    groups = defaultdict(Counter)
    funcs, names, text, end = read_functions(obj, binary, start)
    pos = start
    for raw, edges in funcs.values():
        if not edges:
            groups['no relocations'][raw] += 1
        groups['before fixups'][raw] += 1
        groups['after link'][binary[pos:pos + len(raw)]] += 1
        pos += len(raw)

    @lru_cache(None)
    def signature(i, allow_names):
        # Compare every internal call recursively. External names still require
        # one approved SDK and common entry addresses in a real shared layout.
        raw, edges = funcs[i]
        calls = []
        for p, k, s, a in edges:
            if k == 283:  # CALL26
                assert a == 0
                if s in funcs:
                    target = signature(s, allow_names)
                    if target is None:
                        return None
                else:
                    target = names[s]
                calls.append((p, target))
                continue
            literal = diagnostic(raw, edges, names, text, end, p, k, s, a) if allow_names else None
            if literal is None:
                return None
            calls.append((p, k, literal))
        return raw, tuple(calls)

    keys = {}
    for i in funcs:
        for allow_names, label in [(False, 'calls'), (True, 'calls + diagnostic names')]:
            key = signature(i, allow_names)
            if allow_names:
                keys[i] = key
            if key:
                groups[label][key] += 1
    for p in range(0, shared - 4095, 4096):
        groups['RX pages'][binary[p:p + 4096]] += 1
    print(len(funcs), 'functions,', end, 'instruction bytes,', sum(len(e) for _, e in funcs.values()), 'relocations,',
          shared // 4096, 'eligible pages')
    return groups, (funcs, keys, names, text)


def report(samples):
    for label in sorted(set().union(*samples)):
        a, b, c = (sample[label] for sample in samples)
        # Preserve the largest multiplicity in a single image. Give no credit
        # for merging two functions within a program.
        surplus = (a + b + c) - (a | b | c)
        common = a & b & c

        def size(counts):
            return sum(len(key[0] if isinstance(key, tuple) else key) * n for key, n in counts.items())

        print(label, 'surplus count / bytes', sum(surplus.values()), size(surplus),
              'common to all three, one copy', sum(common.values()), size(common))
        if label.startswith('calls'):
            print('direct SDK imports', sorted({edge[1] for _, calls in surplus
                                                 for edge in calls if isinstance(edge[1], bytes)}))


def layout(obj, offsets, stub, names, length):
    funcs, keys, symbols, text = obj
    out = bytearray(length)
    seen = set()
    for i, (raw, edges) in funcs.items():
        if keys[i] not in offsets:
            continue
        base = offsets[keys[i]]
        seen.add(base)
        out[base:base + len(raw)] = raw
        for p, kind, s, a in edges:
            pc = base + p
            word, = struct.unpack_from('<I', raw, p)
            if kind == 283:
                target = offsets[keys[s]] if s in funcs else stub[symbols[s]]
                delta = target - pc
                assert word == 0x94000000 and delta % 4 == 0 and -(1 << 27) <= delta < (1 << 27)
                word |= (delta // 4) & 0x3ffffff
            else:
                x = p if kind == 275 else p - 4
                n = (struct.unpack_from('<I', raw, x + 8)[0] >> 5) & 65535
                name = text[a:a + n]
                target = names[name]
                out[target:target + n] = name
                if kind == 275:
                    pages = target // 4096 - pc // 4096
                    assert -(1 << 20) <= pages < (1 << 20)
                    word |= ((pages & 3) << 29) | (((pages >> 2) & 0x7ffff) << 5)
                else:
                    assert kind == 277
                    word |= (target & 4095) << 10
            struct.pack_into('<I', out, pc, word)
    assert seen == set(offsets.values())
    # Decode the relocated instructions independently and check each target.
    for i, (raw, edges) in funcs.items():
        if keys[i] not in offsets:
            continue
        base = offsets[keys[i]]
        for p, kind, s, a in edges:
            pc = base + p
            word, = struct.unpack_from('<I', out, pc)
            if kind == 283:
                assert word >> 26 == 0b100101
                displacement = (word & 0x1ffffff) - (word & 0x2000000)
                expect = offsets[keys[s]] if s in funcs else stub[symbols[s]]
                assert pc + displacement * 4 == expect
            elif kind == 275:
                assert (p + 4, 277, s, a) in edges
                assert word & 0x9f00001f == 0x90000000
                add, mov = struct.unpack_from('<II', out, pc + 4)
                assert add & 0xffc003ff == 0x91000000
                imm = ((word >> 29) & 3) | (((word >> 5) & 0x7ffff) << 2)
                delta = imm if imm < 0x100000 else imm - 0x200000
                dest = (pc // 4096 + delta) * 4096 + ((add >> 10) & 4095)
                n = (mov >> 5) & 65535
                assert dest == names[text[a:a + n]]
                assert out[dest:dest + n] == text[a:a + n]
            else:
                assert (p - 4, 275, s, a) in edges
    return out


def main():
    if not __debug__:
        raise SystemExit('Run with Python assertions enabled')
    samples, objects = zip(*(analyze(name) for name in ('sketch', 'sys.home', 'sys.ui_gallery')))
    report(samples)
    # Layout experiment only. Independently resolve each object's own references
    # using a common function order and a hypothetical adjacent private stub page.
    # No code is run. The addresses are offsets from the start of the shared text.
    sigs = [s['calls + diagnostic names'] for s in samples]
    selected = {k for k in sigs[0] if all(s[k] == 1 for s in sigs)}
    while True:
        keep = {k for k in selected if all(not isinstance(e[1], tuple) or e[1] in selected
                                           for e in k[1])}
        if keep == selected:
            break
        selected = keep
    assert selected, 'No unambiguous common group'
    offsets = {}
    pos = 0
    for key in sigs[0]:
        if key in selected:
            offsets[key] = pos
            pos += len(key[0])
    code_len = pos
    imports = sorted({e[1] for k in selected for e in k[1] if isinstance(e[1], bytes)})
    assert len(imports) <= 1024
    stub = {name: -4096 + i * 4 for i, name in enumerate(imports)}
    names = {}
    for literal in sorted({e[2] for k in selected for e in k[1] if len(e) == 3}):
        names[literal] = pos
        pos += len(literal)
    print('Layout', len(selected), 'functions,', code_len, 'code bytes,', pos - code_len,
          'name bytes,', (pos + 4095) // 4096, 'pages, SDK stub targets', imports)
    length = (pos + 4095) // 4096 * 4096
    images = [layout(obj, offsets, stub, names, length) for obj in objects]
    assert images[0] == images[1] == images[2]
    print('Three layouts agree, SHA-256', sha256(images[0]).hexdigest())


if __name__ == '__main__':
    main()
