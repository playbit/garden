"""Exercise the publication boundary on disposable journals, including torn tails."""
from itertools import permutations
from pathlib import Path
from random import Random
from tempfile import TemporaryDirectory

from bench import MODES, store
from pack import (LIMIT, NAME, STAMP, WHOLE, View, body, check, decode, encode,
                  encode_ranges, frames, full, group, row, splice)
from source import merge


def refuse(call):
    try:
        call()
    except ValueError:
        return
    raise AssertionError("expected refusal")


def replacement(mode, file, observed, before, edits):
    result = splice(before, edits)
    return row(file, observed, encode(mode, before, edits, result), result)


def recover(path, grant):
    view = View(grant, pin=True)
    with path.open("rb") as f:
        for frame in frames(f):
            view.apply(frame, local=False)
    return view


def byte_ranges():
    # Narrowing "a" -> "ax" inserts at the start of the following cut.
    parts = [b"a", b"b"]
    edits = [(0, 1, [b"ax"]), (1, 1, [b"y"])]
    for mode in MODES:
        base = parts if mode == "span" else body(parts)
        op, payload = encode(mode, parts, edits, splice(parts, edits))
        check(body(decode(op, payload, base)) == b"axy")

    # Independent oracle: apply edits from the right on a mutable byte array.
    rng = Random(780)
    for _ in range(1000):
        data = rng.randbytes(rng.randrange(512))
        expected = bytearray(data)
        count = rng.randrange(1, min(len(data)+1, 12)+1)
        offsets = sorted(rng.sample(range(len(data)+1), count))
        edits = []
        end = len(data)
        for i in reversed(offsets):
            cut = rng.randrange(end-i+1)
            insert = rng.randbytes(rng.randrange(32))
            expected[i:i+cut] = insert
            edits.append((i, cut, insert))
            end = i
        check(decode(*encode_ranges(edits[::-1]), data) == expected)
    check(decode(*encode_ranges([(0, LIMIT, b"")]), b"x"*LIMIT) == b"")
    refuse(lambda: decode(*encode_ranges([(0, 0, b"x")]), b"x"*LIMIT))


def transaction(mode, path):
    # A move and two replacements in one frame. The second edit inserts
    # before a deletion in the original coordinates.
    files = {1: [b"const A int = 1\n"], 2: [b"a", b"b", b"c"]}
    initial = STAMP.pack(1, 0)
    next_id = STAMP.pack(1, 1)
    birth = group(initial, [row(i, [], full(mode, parts), parts) for i, parts in files.items()]
                  + [row(1, [], (NAME, b"a.g"), b"a.g")])
    first = replacement(mode, 1, [initial], files[1], [(0, 1, [b"const A int = 2\n"])])
    move = row(1, [initial], (NAME, b"b.g"), b"b.g")
    last = replacement(mode, 2, [initial], files[2], [(0, 0, [b"++"]), (1, 1, [])])
    change = group(next_id, [first, move, last])
    old = View(files)
    old.apply(birth)
    # Reopen each byte prefix. Fail closed on incomplete frames. Only
    # the previous verified boundary may be used to repair a known torn append.
    path.write_bytes(birth + change)
    for end in range(len(change) + 1):
        with path.open("r+b") as f:
            f.seek(len(birth))
            f.write(change[:end])
            f.truncate()
        view = View(files)
        with path.open("rb") as f:
            journal = frames(f)
            view.apply(next(journal))
            if 0 < end < len(change):
                refuse(lambda: view.apply(next(journal)))
            else:
                for record in journal:
                    view.apply(record)
        if end < len(change):
            check(view.heads == old.heads and view.receipts == old.receipts)
        else:
            check(body(view.value(1)) == b"const A int = 2\n" and body(view.value(2)) == b"++ac")
            check(view.heads[1, True] == {next_id: b"b.g"})
    view = recover(path, files)
    check(not view.apply(change))  # lost reply
    refuse(lambda: view.apply(group(next_id, [first])))  # divergent retry
    refuse(lambda: view.apply(group(STAMP.pack(1, 2), [first, last])))
    # Failed second rows, including valid checksums over invalid patches.
    bad = [[(0, 2, b""), (1, 1, b"")], [(2, 1, b""), (0, 1, b"")],
           [(1, 0, b"x"), (1, 0, b"y")], [(3, 1, b"")], [(2**32-1, 2, b"")]]
    v = recover(path, files)
    v.grant = {1}
    # Fresh first row, unauthorized or stale second row.
    fresh = row(1, [next_id], full(mode, files[1]), files[1])
    other = row(2, [next_id], full(mode, files[2]), files[2])
    refuse(lambda: v.apply(group(STAMP.pack(1, 2), [fresh, other])))
    check(v.heads == view.heads and v.receipts == view.receipts)
    v.grant = files
    for invalid in [last, fresh, row(2, [next_id], (WHOLE, b"x"), b"y"),
                    row(2, [next_id], (WHOLE, b"x" * (LIMIT+1)), b"x" * (LIMIT+1))]:
        refuse(lambda: v.apply(group(STAMP.pack(1, 2), [fresh, invalid])))
    check(v.heads == view.heads and v.receipts == view.receipts)
    if mode == "range":
        for edits in bad:
            refuse(lambda: decode(*encode_ranges(edits), b"abc"))
            refuse(lambda: old.apply(group(next_id, [
                first, row(2, [initial], encode_ranges(edits), b"")])))
        check(old.receipts.keys() == {initial})
    # Identical bytes restored under fresh stamps still invalidate a stale edit.
    v.apply(group(STAMP.pack(1, 2), [fresh, other]))
    refuse(lambda: v.apply(group(STAMP.pack(1, 3), [first, last])))
    for i in range(len(change)):
        broken = bytearray(change)
        broken[i] ^= 1
        refuse(lambda: old.apply(bytes(broken)))
    print(mode, "transaction bytes", len(change), "page cuts", store(path, "cut"))


def offline(mode, path):
    parts = [b"const FOO int = 123\n", b"const UNUSED int = 7\n"]
    base = STAMP.pack(1, 0)
    birth = group(base, [row(1, [], full(mode, parts), parts),
                         row(1, [], (NAME, b"display.g"), b"display.g")])
    a, b, c, d = (STAMP.pack(i, 1) for i in range(1, 5))
    left = group(a, [replacement(mode, 1, [base], parts, [(0, 1, [parts[0].replace(b"3", b"4")])]),
                     row(1, [base], (NAME, b"new.g"), b"new.g")])
    right = group(b, [replacement(mode, 1, [base], parts, [(1, 1, [parts[1].replace(b"7", b"8")])])])
    third = group(c, [replacement(mode, 1, [base], parts, [(0, 1, [parts[0].replace(b"3", b"5")])]),
                      row(1, [base], (NAME, b""), b"")])  # tombstone
    for edit in [left, right, third]:
        peer = View({1})
        peer.apply(birth)
        peer.apply(edit)
    peer = View({1}, pin=True)
    refuse(lambda: peer.apply(left, local=False))
    peer.apply(birth)
    peer.apply(left)
    refuse(lambda: peer.apply(right))
    peer.apply(right, local=False)
    heads = peer.heads[1, False]
    check(heads.keys() == {a, b} and peer.heads[1, True] == {a: b"new.g"})
    ancestor = body(peer.pins[1, False][base])
    merged = merge(ancestor, body(heads[a]), body(heads[b]))
    check(merged == b"const FOO int = 124\nconst UNUSED int = 8\n")
    resolution = group(d, [row(1, heads, full(mode, merged.splitlines(True)), merged)])
    peer.apply(third, local=False)
    refuse(lambda: peer.apply(resolution))  # late arrival during review
    check(peer.heads[1, False].keys() == {a, b, c})
    check(merge(ancestor, body(heads[a]), body(peer.heads[1, False][c])) is None)
    # A disconnected reviewer can legitimately have committed before C.
    path.write_bytes(birth + left + right)
    reviewer = recover(path, {1})
    reviewer.apply(resolution)
    for order in permutations([left, right, third, resolution]):
        # Retry out-of-order delivery after the required parents arrive.
        path.write_bytes(birth)
        peer = recover(path, {1})
        retry = []
        for frame in order:
            try:
                peer.apply(frame, local=False)
            except ValueError:
                check(frame == resolution)
                retry.append(frame)
                continue
            with path.open("ab") as f:
                f.write(frame)
        with path.open("ab") as f:
            for frame in retry:
                peer.apply(frame, local=False)
                f.write(frame)
        cold = recover(path, {1})
        for frame in order:
            check(not cold.apply(frame, local=False))
        check(cold.heads == peer.heads)
        check(cold.heads[1, True] == {a: b"new.g", c: b""})
        check(cold.heads[1, False] == {c: cold.pins[1, False][c], d: reviewer.value(1)})
        check(body(cold.heads[1, False][c]) == ancestor.replace(b"123", b"125"))
        check(body(cold.pins[1, False][base]) == ancestor)
    print(mode, "offline bytes", len(birth), len(left), len(right), len(third), len(resolution))


if __name__ == "__main__":
    byte_ranges()
    with TemporaryDirectory() as tmp:
        for codec in MODES:
            transaction(codec, Path(tmp) / "cut")
            offline(codec, Path(tmp) / "peer")
