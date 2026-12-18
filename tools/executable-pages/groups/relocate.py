"""Place whole N7 bodies in the test ELF object and check the final flat link."""
from collections import Counter
from dataclasses import dataclass
import struct

import report
from report import PAGE, native, rounded

CALL, JUMP, ADRP, ADD = 283, 282, 275, 277


@dataclass
class Layout:
    selected: set
    positions: dict
    begin: int
    stop: int
    stubs: dict
    pool: dict
    code: bytes


def place(job, roots, mode):
    selected, targets, imports, literals = report.select(job, roots)

    def external(i):
        return any(k == CALL and s not in selected for _, k, s, _ in job.funcs[i][1])

    if mode == 'closed':
        # Greatest subset with no calls out, including transitive dependencies.
        while True:
            keep = {i for i in selected if not external(i)}
            if keep == selected:
                break
            selected = keep
        assert selected and not any(external(i) for i in selected)
    order = sorted(selected, key=job.identity.get)
    assert len({job.identity[i] for i in order}) == len(order)
    if mode == 'direct':
        order.sort(key=external)

    code, positions = bytearray(), {}

    def put(i):
        assert i not in positions
        positions[i] = len(code)
        code.extend(job.funcs[i][0])

    # Keep cell_main first. Fill up to the page boundary with complete
    # private bodies, preserving their order within each partition.
    first = next(iter(job.funcs))
    assert job.names[first] == b'cell_main' and first not in selected
    put(first)
    start = job.table[b'cell_main'][0] - job.table[b'__binary_start'][0]
    packed = mode in ('packed', 'padded')
    branches = {}
    if packed:
        branches = {job.names.index(name): name for name in imports}
        branches.update({i: name for name, i in targets.items()})
        assert len(branches) == 6
    room = 4 * len(branches)
    begin = rounded(start + len(code) + room) - start
    for i, (raw, _) in job.funcs.items():
        if i not in selected and i != first and len(code) + len(raw) <= begin - room:
            put(i)
    code.extend(bytes(begin - room - len(code)))
    stubs = {}
    for i in sorted(branches, key=branches.get):
        stubs[i] = len(code)
        code.extend(struct.pack('<I', 0x14000000))
    assert len(code) == begin
    for i in order:
        put(i)
    pool = {}
    if packed:
        for literal in sorted(literals):
            pool[literal] = len(code)
            code.extend(literal)
        unit = PAGE if mode == 'padded' else 4
        code.extend(bytes((begin - len(code)) % unit))
    stop = len(code)
    for i in job.funcs:
        if i not in positions:
            put(i)
    assert len(positions) == len(job.funcs) and len(code) % 4 == 0
    return Layout(selected, positions, begin, stop, stubs, pool, bytes(code))


def diagnostic(job, i, edge):
    raw, edges = job.funcs[i]
    name = native.diagnostic(raw, edges, job.names, job.text, job.end, *edge)
    assert name is not None
    return name


def rewrite(job, layout):
    # The test encoder always emits .text, .rela.text, .symtab in that order.
    # Point the first two section headers at replacement data in the scratch
    # object. Only live sections reach the flat executable.
    obj = bytearray(job.elf)
    symbols, = struct.unpack_from('<Q', obj, 4 * 64 + 24)
    growth = len(layout.code) - job.end
    assert growth >= 0 and job.names[2] == b'$d'
    struct.pack_into('<Q', obj, symbols + 2 * 24 + 8, len(layout.code))
    for i, pos in layout.positions.items():
        struct.pack_into('<Q', obj, symbols + i * 24 + 8, pos)
    if b'cell_binary_flags' in job.names:
        at = symbols + job.names.index(b'cell_binary_flags') * 24
        if struct.unpack_from('<H', obj, at + 6)[0] == 1:
            value, = struct.unpack_from('<Q', obj, at + 8)
            assert value >= job.end
            struct.pack_into('<Q', obj, at + 8, value + growth)

    rel = bytearray()

    def emit(pc, kind, s, a):
        rel.extend(struct.pack('<QIIq', pc, kind, s, a))

    for i, pos in layout.positions.items():
        if pos == layout.begin:
            for s, slot in layout.stubs.items():
                emit(slot, JUMP, s, 0)
        for edge in job.funcs[i][1]:
            p, k, s, a = edge
            if k == CALL:
                if i in layout.selected and s in layout.stubs:
                    s, a = 3, layout.stubs[s]  # STT_SECTION for .text
            elif s == 3:
                assert job.end <= a < len(job.text)
                if i in layout.selected and layout.pool:
                    a = layout.pool[diagnostic(job, i, edge)]
                else:
                    a += growth
            emit(pos + p, k, s, a)
    for index, payload in ((1, layout.code + job.text[job.end:]), (2, rel)):
        obj.extend(bytes(-len(obj) % 8))
        struct.pack_into('<QQ', obj, (index + 1) * 64 + 24, len(obj), len(payload))
        obj.extend(payload)
    return bytes(obj)


def destination(data, pos, kind):
    word, = struct.unpack_from('<I', data, pos)
    if kind in (CALL, JUMP):
        assert word >> 26 == (37 if kind == CALL else 5)
        return pos + 4 * ((word & 0x1ffffff) - (word & 0x2000000))
    assert kind == ADRP and word & 0x9f000000 == 0x90000000
    add, = struct.unpack_from('<I', data, pos + 4)
    reg = word & 31
    assert add & 0xffc003ff == 0x91000000 | reg << 5 | reg
    pages = ((word >> 29) & 3) | (((word >> 5) & 0x7ffff) << 2)
    if pages >= 1 << 20:
        pages -= 1 << 21
    return (pos // PAGE + pages) * PAGE + ((add >> 10) & 4095)


def verify(job, layout, data, table):
    # Decode against the original object, never against the new relocation list.
    base = table[b'__binary_start'][0]
    start = table[b'cell_main'][0] - base
    assert base == job.table[b'__binary_start'][0] and start == job.table[b'cell_main'][0] - base
    if layout.selected:
        assert (start + layout.begin) % PAGE == 0
    assert start + layout.stop <= table[b'__binary_shared'][0]
    assert data[start + len(layout.code):start + len(layout.code) + len(job.text) - job.end] == job.text[job.end:]
    shift = table[b'__bss_end'][0] - job.table[b'__bss_end'][0]
    counts = Counter()
    for s, pc in layout.stubs.items():
        assert destination(data, start + pc, JUMP) == table[job.names[s]][0] - base
    for i, (raw, edges) in job.funcs.items():
        addr = start + layout.positions[i]
        assert table[job.names[i]] == (base + addr, len(raw))
        old = job.table[job.names[i]][0] - base
        end = 0
        for j, edge in enumerate(edges):
            p, k, s, a = edge
            if k == ADD:
                assert j and edges[j - 1] == (p - 4, ADRP, s, a)
                continue
            assert end <= p and data[addr + end:addr + p] == raw[end:p]
            actual = destination(data, addr + p, k)
            if k == CALL:
                assert a == 0
                expected = table[job.names[s]][0] - base
                if i in layout.selected and s not in layout.selected:
                    counts['out'] += 1
                    if layout.stubs:
                        expected = start + layout.stubs[s]
                elif i not in layout.selected and s in layout.selected:
                    counts['in'] += 1
                    if i in layout.stubs:
                        counts['back'] += 1
                end = p + 4
            else:
                assert edges[j + 1] == (p + 4, ADD, s, a)
                assert data[addr + p] & 31 == raw[p] & 31
                end = p + 8
                if s in job.funcs:
                    expected = table[job.names[s]][0] - base + a
                    counts['taken'] += 1
                elif s == 3:
                    expected = start + len(layout.code) + a - job.end
                    if i in layout.selected and layout.pool:
                        name = diagnostic(job, i, edge)
                        expected = start + layout.pool[name]
                        assert data[expected:expected + len(name)] == name
                    counts['literal'] += 1
                else:
                    # Same BSS input order, sizes and alignment as the control.
                    assert s == 4 and job.names[s] == b''
                    expected = destination(job.flat, old + p, k) + shift
                    assert len(data) <= expected < table[b'__bss_end'][0] - base
                    counts['global'] += 1
            assert actual == expected, (job.names[i], p, k, s, actual, expected)
        assert data[addr + end:addr + len(raw)] == raw[end:]
    if layout.stubs:
        assert counts['back'] and counts['out']
    return counts
