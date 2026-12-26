"""Generate journals, measure Garden pages and time verified cold replay."""
import csv
from hashlib import sha256
import os
from pathlib import Path
import resource
import statistics
import subprocess
import sys
from time import perf_counter_ns as now
import tracemalloc

import inputs
from pack import STAMP, View, body, check, encode, frames, full, group, row, splice

MODES = ("whole", "span", "range")


def seed(mode, files, serial=0):
    return group(STAMP.pack(1, serial), [
        row(i, [], full(mode, parts), parts) for i, parts in files.items()
    ])


def state(files):
    return sha256(b"".join(sha256(body(files[i])).digest() for i in sorted(files))).hexdigest()


def replay(path, file_count, offset):
    view = View(range(1, file_count + 1))
    if offset:
        snapshot = path.with_suffix(".snapshot").read_bytes()
        check(int.from_bytes(snapshot[:8], "little") == offset)
        view.apply(snapshot[8:])
    with path.open("rb") as f:
        f.seek(offset)
        for frame in frames(f):
            view.apply(frame)
    return view


def cold(path, file_count, offset, expected):
    # No fixture generator or old view resident. Time without allocation tracing.
    times = []
    for _ in range(5):
        start = now()
        view = replay(path, file_count, offset)
        times.append(now() - start)
        check(state({i: view.value(i) for i in view.grant}) == expected)
        del view
    rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    tracemalloc.start()
    view = replay(path, file_count, offset)
    live, peak = tracemalloc.get_traced_memory()
    tracemalloc.stop()
    index = sys.getsizeof(view.receipts)
    index += sum(sys.getsizeof(k) + sys.getsizeof(v) for k, v in view.receipts.items())
    print(min(times), statistics.median(times), max(times), rss, live, peak, index)


def measure(path, files, offset):
    result = subprocess.check_output([sys.executable, __file__, "cold", path,
                                      str(len(files)), str(offset), state(files)])
    return dict(zip(("min_ns", "median_ns", "max_ns", "rss", "live", "peak", "index"),
                    map(int, result.split()), strict=True))


def store(path, *args):
    result = subprocess.run(["_build/edit-store", path, *args], capture_output=True, text=True)
    if args == ("64", "batch") and result.returncode == 1 and result.stderr == "edit-store: reserve leaf\n":
        return {"writes": "capacity"}
    if result.stderr:
        print(result.stderr, file=sys.stderr)
    result.check_returncode()
    return {key: int(val) for key, val in (term.split("=") for term in result.stdout.split())}


def write(path, mode, initial, steps, long):
    files = initial.copy()
    view = View(files.keys())
    frame = seed(mode, files)
    seed_size = len(frame)
    offset = snapshots = payload = 0
    publish = []
    with path.open("xb") as f:
        f.write(frame)
        view.apply(frame)
        for serial, step in enumerate(steps, 1):
            rows = []
            for i, edits in step.items():
                before = files[i]
                files[i] = splice(before, edits)
                change = encode(mode, before, edits, files[i])
                payload += len(change[1])
                rows.append(row(i, view.heads[i, False], change, files[i]))
            frame = group(STAMP.pack(1, serial), rows)
            start = now()
            view.apply(frame)
            f.write(frame)
            publish.append(now() - start)
            for i in step:
                check(body(view.value(i)) == body(files[i]))
            if long and serial % 256 == 0:
                # One-file read accelerator. The journal remains authoritative.
                offset = f.tell()
                snapshot = offset.to_bytes(8, "little") + seed(mode, files, serial)
                snapshots += path.with_suffix(".snapshot").write_bytes(snapshot)
        f.flush()
        os.fsync(f.fileno())
    return files, offset, snapshots, seed_size, payload, publish


def histories():
    for label, files, steps in inputs.cases():
        yield label, files, steps, False
    for n in (319, 2111, 8255):
        files = {1: [inputs.tiny(i, 10000 + i, 64) for i in range(256)]}
        steps = []
        for j in range(n):
            i = 97 * j % 256
            steps.append({1: [(i, 1, [inputs.tiny(i, 30000 + j, 64)])]})
        yield f"long-{n}", files, steps, True


def run(root):
    root.mkdir()
    out = None
    for label, initial, steps, long in histories():
        expected = None
        for mode in MODES:
            path = root / f"{label}-{mode}.log"
            files, offset, snapshots, size, payload, publish = write(path, mode, initial, steps, long)
            if expected is None:
                expected = state(files)
            check(state(files) == expected)
            stat = path.stat()
            result = dict(case=label, mode=mode, seed=size, history=stat.st_size-size,
                          payload=payload, allocated=stat.st_blocks*512,
                          first_ns=statistics.median(publish[:64]),
                          last_ns=statistics.median(publish[-64:]))
            result.update(store(path, "64"))
            if not long:
                result["individual"] = store(path, "1")["total_pages"]
            else:
                result["individual"] = ""
            result["batch_writes"] = store(path, "64", "batch")["writes"]
            result.update(measure(path, files, 0))
            snap = path.with_suffix(".snapshot")
            extra = measure(path, files, offset) if offset else {}
            result.update(snapshots=snapshots, snapshot=snap.stat().st_size if offset else 0,
                          tail=stat.st_size-offset if offset else 0,
                          fast_ns=extra.get("median_ns"), fast_peak=extra.get("peak"))
            if out is None:
                out = csv.DictWriter(sys.stdout, result)
                out.writeheader()
            out.writerow(result)
            sys.stdout.flush()


if __name__ == "__main__":
    if sys.argv[1] == "cold":
        cold(Path(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5])
    else:
        run(Path(sys.argv[1]))
