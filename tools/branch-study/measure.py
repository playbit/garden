"""Fresh files per trial. Times in microseconds, storage in bytes."""
import os
from pathlib import Path
import sqlite3
import statistics
import sys
import tempfile
from time import perf_counter_ns as ticks

from model import Owner, digest, revision

DEPTH = 2048
FORKS = 2048
SAVES = 128


def summary(label, samples):
    ordered = sorted(samples)
    print(label, len(samples), "p50/p95 us",
          round(statistics.median(ordered)/1000, 2),
          round(ordered[(95*len(ordered)-1)//100]/1000, 2))


def trial(path, files):
    print("file" if files else "direct", "load", os.getloadavg(), flush=True)
    a = Owner(path, files)
    history = []
    prev = []
    for i in range(DEPTH):
        tree = revision(i, prev, str(i).encode(), b"slow")
        history.append((digest(tree), tree))
        prev = [digest(tree)]
    with a.db:
        a.db.executemany("insert into tree values(?,?)", history)
    a.publish(1, 1, "birth", key=history[-1][0], name="Main")
    fork, data = history[DEPTH//2]
    assert fork in a.verified

    def size():
        pages, = a.db.execute("pragma page_count").fetchone()
        unit, = a.db.execute("pragma page_size").fetchone()
        return pages * unit

    def wal():
        return Path(str(path) + "-wal").stat().st_size

    initial, log = size(), wal()
    times = []
    for i in range(2, FORKS+2):
        name = f"b{i:04}"
        start = ticks()
        a.publish(i, i, "birth", key=fork, name=name)
        times.append(ticks()-start)
    summary("fork", times)
    print("fork pages and WAL B/branch", (size()-initial)/FORKS, (wal()-log)/FORKS)
    assert a.db.execute("select count(*) from tree").fetchone()[0] == DEPTH

    times = []
    for i in range(2, FORKS+2):
        start = ticks()
        body = a.get(a.entries[i].heads[i])
        times.append(ticks()-start)
        assert body == data
    summary("first read", times)
    times = []
    for _ in range(31):
        start = ticks()
        rows = a.listing()
        times.append(ticks()-start)
        assert len(rows) == FORKS + 1
    summary("enumerate", times)

    times = []
    watch = []
    listeners = [(i, a.entries[i].token()) for i in range(2, 11)]
    initial, log = size(), wal()
    for i in range(SAVES):
        branch = FORKS+1-i
        seen = a.entries[branch].token()
        tree = revision(DEPTH+i, [fork], str(i).encode(), b"fast")
        start = ticks()
        a.publish(FORKS+2+i, branch, "save", seen, a.seal(tree))
        end = ticks()
        woke = [b for b, token in listeners if a.changed(b, token)]
        watch.append(ticks()-end)
        times.append(end-start)
        assert not woke
    summary("first save", times)
    summary("nine token rechecks", watch)
    print("save pages and WAL B/save", (size()-initial)/SAVES, (wal()-log)/SAVES)
    expected = a.entries
    a.db.close()
    times = []
    for _ in range(11):
        start = ticks()
        a = Owner(path, files)
        times.append(ticks()-start)
        assert a.entries == expected and a.get(fork) == data
        a.db.close()
    summary("reopen", times)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("run with assertions enabled")
    print(sys.version, "SQLite", sqlite3.sqlite_version)
    for files in (False, True, True, False):
        with tempfile.TemporaryDirectory() as d:
            trial(Path(d) / "owner", files)
