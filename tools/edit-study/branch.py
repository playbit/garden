"""Fork a pinned immutable journal and admit a competing edit from its seed."""
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from time import perf_counter_ns as now

from bench import MODES, replay
from inputs import tiny
from pack import STAMP, View, body, check, encode, frames, group, row, splice


def edit(mode, writer, parent, parts, i):
    change = [(i, 1, [tiny(i, 90000 + writer, 64)])]
    result = splice(parts, change)
    frame = group(STAMP.pack(writer, 1), [
        row(1, [parent], encode(mode, parts, change, result), result)
    ])
    return frame, body(result)


def trial(path, fork, mode, n):
    view = replay(path, 1, 0)
    tip = STAMP.pack(1, n)
    # The harness keeps the parent journal for the life of both branches.
    # The local mount supplies the mapping from tip to immutable journal.
    start = now()
    fork.write_bytes(tip + view.receipts[tip] + (2).to_bytes(8, "little"))
    created = now()
    parts = body(view.value(1)).splitlines(True)
    frame, expected = edit(mode, 2, tip, parts, 0)
    view.apply(frame)
    with fork.open("ab") as f:
        f.write(frame)
    published = now()

    # Reopen the branch, checking the selected parent and its frame digest.
    start_read = now()
    child = replay(path, 1, 0)
    with fork.open("rb") as f:
        parent = f.read(16)
        check(parent == tip and f.read(32) == child.receipts[parent])
        writer = int.from_bytes(f.read(8), "little")
        for change in frames(f):
            child.apply(change)
    check(child.heads[1, False].keys() == {STAMP.pack(writer, 1)})
    check(body(child.value(1)) == expected)
    opened = now()

    current = replay(path, 1, 0)
    check(current.heads[1, False].keys() == {tip} and body(current.value(1)) == body(parts))
    # Read the pinned original version separately. Only the original and
    # current bodies need to be resident for this particular delivery.
    origin = STAMP.pack(1, 0)
    with path.open("rb") as f:
        base = View({1})
        base.apply(next(frames(f)))
    current.pins = {(1, False): {**base.heads[1, False], **current.heads[1, False]}}
    alternative, other = edit(mode, 3, origin, body(base.value(1)).splitlines(True), 1)
    late = now()
    current.apply(alternative, local=False)
    admitted = now()
    versions = current.heads[1, False]
    check(versions.keys() == {tip, STAMP.pack(3, 1)})
    check(body(versions[STAMP.pack(3, 1)]) == other and body(versions[tip]) == body(parts))
    return (len(frame), fork.stat().st_blocks * 512, created-start, published-created,
            opened-start_read, admitted-late)


if __name__ == "__main__":
    print("edits codec first_bytes allocated create_ns first_ns cold_ns late_ns")
    with TemporaryDirectory() as tmp:
        for n in (319, 2111, 8255):
            for mode in MODES:
                path = Path(sys.argv[1]) / f"long-{n}-{mode}.log"
                print(n, mode, *trial(path, Path(tmp) / path.name, mode, n))
