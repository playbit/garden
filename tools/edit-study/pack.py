"""Disposable one-directory journal. Inputs are trusted fixtures, never user stores."""
from hashlib import sha256
from struct import Struct

U32 = Struct("<I")
PAIR = Struct("<II")
TRIPLE = Struct("<III")
STAMP = Struct("<QQ")  # writer, serial within one fixed project
GROUP = Struct("<16sH")
ROW = Struct("<QBBII32s")  # stable file, op, observed count, payload and result sizes, hash
LIMIT = 1 << 20
WHOLE, SPANS, ONE_SPAN, MANY_SPANS, RANGE, RANGES, NAME = range(7)


def check(condition):
    if not condition:
        raise ValueError("invalid edit")


class Reader:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def take(self, n):
        start = self.pos
        self.pos += n
        check(self.pos <= len(self.data))
        return self.data[start:self.pos]

    def read(self, fmt):
        return fmt.unpack(self.take(fmt.size))

    def end(self):
        return self.pos == len(self.data)


def body(value):
    return value if isinstance(value, bytes) else b"".join(value)


def splice(base, edits):
    """Positions are in the same base, even after an insertion or deletion."""
    pieces = []
    cursor = size = 0
    previous = -1
    for start, cut, data in edits:
        check(previous < start and cursor <= start <= start + cut <= len(base))
        size += start - cursor + len(data)
        check(size <= LIMIT)
        pieces.extend((base[cursor:start], data))
        cursor = start + cut
        previous = start
    check(size + len(base) - cursor <= LIMIT)
    pieces.append(base[cursor:])
    if isinstance(base, bytes):
        return b"".join(pieces)
    return [span for piece in pieces for span in piece]


def narrow(old, new):
    left = 0
    while left < min(len(old), len(new)) and old[left] == new[left]:
        left += 1
    a, b = len(old), len(new)
    while min(a, b) > left and old[a-1] == new[b-1]:
        a -= 1
        b -= 1
    return left, a - left, new[left:b]


def ranges(parts, edits):
    out = []
    i = offset = 0
    for start, count, replacement in edits:
        offset += sum(map(len, parts[i:start]))
        i = start
        left, cut, data = narrow(body(parts[start:start+count]), body(replacement))
        at = offset + left
        # An append to one span can land at the next span's first byte.
        if out and out[-1][0] == at:
            check(out[-1][1] == 0)
            data = out.pop()[2] + data
        out.append((at, cut, data))
    return out


def encode_ranges(edits):
    if len(edits) == 1:
        start, cut, data = edits[0]
        return RANGE, PAIR.pack(start, cut) + data
    return RANGES, b"".join(TRIPLE.pack(i, n, len(d)) + d for i, n, d in edits)


def encode_parts(parts):
    return b"".join(U32.pack(len(p)) + p for p in parts)


def encode(mode, parts, edits, result):
    if mode == "whole":
        return WHOLE, body(result)
    if mode == "range":
        return encode_ranges(ranges(parts, edits))
    check(mode == "span")
    if len(edits) == 1 and edits[0][1] == len(edits[0][2]) == 1:
        return ONE_SPAN, U32.pack(edits[0][0]) + edits[0][2][0]
    return MANY_SPANS, b"".join(TRIPLE.pack(i, n, len(d)) + encode_parts(d)
                                for i, n, d in edits)


def full(mode, parts):
    if mode == "span":
        return SPANS, encode_parts(parts)
    return WHOLE, body(parts)


def decode(op, data, base):
    if op in (WHOLE, NAME):
        return data
    r = Reader(data)
    if op == SPANS:
        parts = []
        while not r.end():
            parts.append(r.take(*r.read(U32)))
        return parts
    check(base is not None and bool(data))
    check(isinstance(base, bytes) == (op in (RANGE, RANGES)))
    if op == RANGE:
        return splice(base, [(*r.read(PAIR), data[PAIR.size:])])
    if op == ONE_SPAN:
        return splice(base, [(*r.read(U32), 1, [data[U32.size:]])])
    check(op in (RANGES, MANY_SPANS))
    edits = []
    while not r.end():
        start, cut, count = r.read(TRIPLE)
        if op == RANGES:
            value = r.take(count)
        else:
            value = [r.take(*r.read(U32)) for _ in range(count)]
        edits.append((start, cut, value))
    return splice(base, edits)


def row(file, observed, encoding, result):
    op, payload = encoding
    data = body(result)
    header = ROW.pack(file, op, len(observed), len(payload), len(data), sha256(data).digest())
    return header + b"".join(sorted(observed)) + payload


def group(stamp, rows):
    data = GROUP.pack(stamp, len(rows)) + b"".join(rows)
    size = U32.pack(len(data) + 32)
    return size + sha256(size + data).digest() + data


class View:
    """Linear replay keeps live heads and a receipt index. Offline tests pin history."""
    def __init__(self, grant, pin=False):
        self.grant = grant
        self.heads = {}
        self.receipts = {}
        self.pins = {} if pin else None

    def value(self, file):
        value, = self.heads[file, False].values()
        return value

    def apply(self, frame, local=True):
        # Validate the entire group before changing even one entry.
        check(len(frame) >= 4)
        size, = U32.unpack_from(frame)
        check(32 <= size == len(frame) - 4 and size <= LIMIT * 2)
        digest = frame[4:36]
        check(sha256(frame[:4] + frame[36:]).digest() == digest)
        r = Reader(frame[36:])
        stamp, count = r.read(GROUP)
        check(count > 0)
        if stamp in self.receipts:
            check(self.receipts[stamp] == digest)
            return False
        staged = {}
        for _ in range(count):
            file, op, n, length, final, expected = r.read(ROW)
            key = (file, op == NAME)
            check(file in self.grant and key not in staged and final <= LIMIT)
            seen = {r.take(16) for _ in range(n)}
            heads = self.heads.get(key, {})
            check(len(seen) == n and (not local or seen == heads.keys()))
            check(bool(seen) == bool(heads))
            known = heads if self.pins is None else self.pins.get(key, {})
            check(seen <= known.keys())
            base = known[next(iter(seen))] if n == 1 else None
            value = decode(op, r.take(length), base)
            data = body(value)
            check(len(data) == final and sha256(data).digest() == expected)
            staged[key] = {k: v for k, v in heads.items() if k not in seen}
            staged[key][stamp] = value
        check(r.end())
        self.heads.update(staged)
        if self.pins is not None:
            for key, values in staged.items():
                self.pins.setdefault(key, {})[stamp] = values[stamp]
        self.receipts[stamp] = digest
        return True


def frames(stream):
    while prefix := stream.read(4):
        check(len(prefix) == 4)
        size, = U32.unpack(prefix)
        check(size <= 2 * LIMIT)
        data = stream.read(size)
        check(len(data) == size)
        yield prefix + data
