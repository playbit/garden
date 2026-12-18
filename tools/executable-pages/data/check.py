"""Recover placement independently from the stock object and check every linked literal pair."""
from collections import Counter
import re
import struct
import sys

from collect import OUT, CASES, SPACES, linker

sys.path.insert(0, 'tools/executable-pages')
import native

PAGE = 4096


def u64(image, pos):
    return struct.unpack_from('<Q', image, pos)[0]


def slots(image):
    assert image[-140:-132] == b'GRNPRG4\0'
    if not image[4] & 2:
        return []
    magic, n, reserved = struct.unpack_from('<8sII', image, len(image) - 156)
    assert magic == b'GRNAS02\0' and n and not reserved
    ids = [image[i:i+32] for i in range(len(image) - 156 - n * 32, len(image) - 156, 32)]
    assert ids == sorted(set(ids))
    return ids


def decode(image, pc):
    high, low = struct.unpack_from('<II', image, pc)
    assert high & 0x9f000000 == 0x90000000 and low & 0xffc00000 == 0x91000000
    assert high & 31 == low & 31 == (low >> 5) & 31
    imm = ((high >> 5) & 0x7ffff) * 4 + ((high >> 29) & 3)
    return (pc // PAGE + ((imm ^ 0x100000) - 0x100000)) * PAGE + ((low >> 10) & 4095)


def large(data):
    for i in range(8, len(data), 16):
        op, n = struct.unpack_from('<H6xQ', data, i)
        if op == 35 and n >= 512:
            chunks = range(i + 16, i + 16 + 16 * ((n + 7) // 8), 16)
            assert all(struct.unpack_from('<H', data, j)[0] == 36 for j in chunks)
            yield b''.join(data[j+8:j+16] for j in chunks)[:n]


def check(label, blob, pads):
    path = OUT / ('assets' if blob else 'flat') / (label + '.bin')
    flat = path.read_bytes()
    image = flat if blob else (OUT / 'order' / path.name).read_bytes()
    start = int(path.with_suffix('.start').read_text())
    funcs, _, text, end = native.read_functions(path.with_suffix('.o').read_bytes(), flat, start)
    data = path.with_suffix('.in').read_bytes()
    pool = text[end:]
    split = u64(image, 56)
    assert image[:56] == flat[:56] and split <= len(image)
    assert image[split:] == flat[u64(flat, 56):]
    assert slots(image) == slots(flat)
    if label == 'spaces':
        pos = (struct.unpack_from('<I', image, 4)[0] & ~3) - linker.BASE
        assert pos == start + end + (16 + 32 * len(slots(image)) if slots(image) else 0)
        assert image[pos:pos + len(SPACES)] == SPACES
    counts = Counter() if blob else Counter(large(data))
    spans = []
    tail = bytearray()
    for value in sorted(counts, key=lambda v: (len(v), v)):
        positions = [m.start() for m in re.finditer(re.escape(value), pool)]
        assert len(positions) == counts[value]
        spans.extend((p, len(value), len(tail)) for p in positions)
        tail.extend(value)
    spans.sort()
    origin = split - len(tail)
    pad = next(pads) if tail else 0
    assert not tail or split % PAGE == 0 and 0 <= pad < PAGE
    assert image[origin-pad:split] == bytes(pad) + tail
    private = bytearray()
    cursor = slack = 0
    for p, size, _ in spans:
        assert p >= cursor
        private.extend(pool[cursor:p])
        private.extend(bytes(size % 4))
        slack += size % 4
        cursor = p + size
    private.extend(pool[cursor:])
    base = start + end
    assert base + len(private) <= origin - pad
    assert image[base:base+len(private)] == private
    if not tail:
        assert image == flat

    def address(offset):
        dest = base + offset
        for p, size, target in spans:
            if p > offset:
                break
            if offset < p + size:
                return origin + target + offset - p
            dest -= size // 4 * 4
        return dest

    pc = start
    refs = 0
    for raw, edges in funcs.values():
        for i, (pos, kind, sym, addend) in enumerate(edges):
            if sym != 3:
                continue
            if kind == 277:
                assert i and edges[i-1] == (pos - 4, 275, sym, addend)
                continue
            assert kind == 275 and edges[i+1] == (pos + 4, 277, sym, addend)
            assert end <= addend < len(text)
            assert decode(flat, pc + pos) == start + addend
            assert decode(image, pc + pos) == address(addend - end)
            refs += 1
        pc += len(raw)
    assert pc == base
    print(label, path.parent.name, len(data), len(flat), len(image), split, len(image) - split,
          u64(image, 8), len(tail), pad, slack, refs, len(slots(image)))
    return image, bytes(tail)


def checked():
    pads = iter(map(int, re.findall(rb'padding (\d+)', (OUT / 'padding').read_bytes())))
    cases = {}
    for label in CASES:
        ordered, tail = check(label, False, pads)
        blob, _ = check(label, True, pads)
        flat = (OUT / 'flat' / (label + '.bin')).read_bytes()
        added = [k for k in slots(blob) if (OUT / k.hex()).exists()]
        assert [k for k in slots(blob) if k not in added] == slots(flat)
        stop = u64(ordered, 56)
        cases[label] = (flat, ordered, blob, ordered[stop-len(tail)//PAGE*PAGE:stop])
    return cases
