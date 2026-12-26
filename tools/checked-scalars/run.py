"""Run from the Garden root. All timings use the guest architectural counter."""
import math
import re
import statistics
import struct
import sys
from collections import defaultdict
from contextlib import contextmanager

import check
import resident
from build import BASE, MODES

sys.path.insert(0, "tests/compiler")
import test
sys.path.insert(0, "tools")
import selection


def session(mode, action, image="_build/initramfs.cpio", scratch=False):
    path = BASE / mode
    driver = path / "driver.main/app.bin"
    targets = {"tests.trial.main": path / "trial.main/app.bin"}
    if mode == "remote":
        targets["tests.trial.serve"] = path / "trial.serve/app.bin"
    if scratch:
        key = "tests.trial.serve" if mode == "remote" else "tests.trial.main"
        targets[key] = targets[key].parent / "scratch/app.bin"
    rows = selection.selection(driver, {}, [], targets)
    return test.session(action, parent=driver, selection=selection.word(0, rows), image=image, batch=True)


def word(n):
    return struct.pack("<I", n)


@contextmanager
def group(peer, count):
    peer.sendall(word(count))
    hz, startup = struct.unpack("<qq", test.receive(peer, 16))
    assert hz > 0 and startup > 0

    def query(source):
        peer.sendall(word(len(source) + 1) + source)
        samples = []
        answers = []
        for _ in range(count):
            status, size, ticks, begin, end, n = struct.unpack("<IIqqqI", test.receive(peer, 36))
            assert n == size <= 61440 and end >= begin and 0 <= ticks <= end - begin
            answers.append((status, bytes(test.receive(peer, n))))
            samples.append((begin, end, ticks))
        assert answers[0] == answers[-1]
        return answers[0], samples

    yield query, startup, hz
    peer.sendall(word(0))
    assert test.receive(peer, 1) == b"D"


def verify(modes):
    oracle = {}
    reference = {}

    def original(peer):
        def compiler(source):
            if source not in oracle:
                data = b"\1\0" + b"".join(word(len(x)) + x for x in (b"", b"", b"file.g", source))
                reply = test.exchange(peer, data, 1 << 20)
                oracle[source] = reply[0], bytes(reply[1:])
            return oracle[source]

        for mode in modes:
            def exercise(client):
                with group(client, 1) as (query, _, _):
                    answers = []

                    def read(source):
                        result, _ = query(source)
                        assert reference.setdefault(source, result) == result, (source, result, reference[source])
                        answers.append(result[0])
                        return result
                    check.check(read, compiler)
                    print(mode, len(answers), "checks", answers.count(0), "accepted", flush=True)
            session(mode, exercise)
    test.session(original, parent="_build/tests/compiler/frontend.g.bin", batch=True)


def edits(name):
    doc = check.case(name)
    edit = doc.replace(b"-8 *", b"-7 *").replace(b"0x2F6FD0", b"0xFF0000")
    assert edit != doc
    return doc, edit


FILES = ("clock", "appearance", "reference")


def memory(modes):
    image = resident.build()
    for mode in modes:
        for count in (1, 2):
            def exercise(peer):
                with group(peer, count) as (query, _, _):
                    for name in FILES:
                        for doc in edits(name):
                            assert query(doc)[0][0] == 0
            rows = resident.parse(session(mode, exercise, image))
            assert len(rows) == count + (mode == "remote") + 2, rows
            # The driver awaits every child before exiting. Init exits last.
            cells = sorted(rows[:-2], key=lambda r: r.slot)
            work = BASE / mode
            expected = [(work / "trial.main/app.bin").stat().st_size] * count
            if mode == "remote":
                expected.append((work / "trial.serve/app.bin").stat().st_size)
            assert sorted(r.size for r in cells) == sorted(expected), rows
            assert rows[-2].size == (work / "driver.main/app.bin").stat().st_size, rows
            shared = {r.binary: r.shared for r in cells}
            total = sum(r.private for r in cells) + sum(shared.values())
            print("resident", mode, count, total, cells, flush=True)
            if mode == "baseline":
                continue

            def first(peer):
                for doc in [*(check.case(n) for n in FILES),
                            b"".join(f"const V{i} int = {i}\n".encode() for i in range(64))]:
                    with group(peer, count) as (query, _, _):
                        assert query(doc)[0][0] == 0
            log = session(mode, first, scratch=True)
            sizes = list(map(int, re.findall(rb"scratch (\d+)", log)))
            assert len(sizes) == (len(FILES) + 1) * count, log
            print("peak scratch", mode, count, sizes, flush=True)


def pair(values):
    return f"{statistics.median(values):.2f}/{sorted(values)[math.ceil(.95 * len(values)) - 1]:.2f}"


def timing(modes, rounds=21, warm=10):
    times = defaultdict(list)
    overlap = defaultdict(int)
    expected = {}
    for mode in modes:
        def measure(peer):
            for i in range(rounds):
                for name in FILES:
                    docs = edits(name)
                    for count in ((1, 2) if i % 2 == 0 else (2, 1)):
                        with group(peer, count) as (query, startup, hz):
                            us = 1e6 / hz
                            times[mode, count, "start"].append(startup * us)
                            for j in range(warm + 1):
                                doc = docs[j % 2]
                                answer, samples = query(doc)
                                assert answer[0] == 0
                                if mode == "baseline":
                                    assert not answer[1]
                                else:
                                    assert answer[1] and expected.setdefault(doc, answer) == answer
                                    assert expected.get(docs[1 - j % 2]) != answer
                                key = mode, count, name, "warm" if j else "cold"
                                if count == 2 and max(s[0] for s in samples) < min(s[1] for s in samples):
                                    overlap[key] += 1
                                for begin, end, check_ticks in samples:
                                    times[key, "check"].append(check_ticks * us)
                                    times[key, "total"].append((end - begin) * us)
                                    times[key, "rest"].append((end - begin - check_ticks) * us)
        session(mode, measure)
        for count in (1, 2):
            print(mode, count, "startup", pair(times[mode, count, "start"]))
            for name in FILES:
                for phase in ("cold", "warm"):
                    key = mode, count, name, phase
                    print(*key, *(pair(times[key, metric]) for metric in ("check", "total", "rest")),
                          "n", len(times[key, "total"]), "pairs overlapping", overlap[key], flush=True)


if __name__ == "__main__":
    task, *modes = sys.argv[1:]
    if task == "verify":
        verify(modes or MODES[1:])
    elif task == "memory":
        memory(modes or MODES)
    elif task == "time":
        timing(modes or MODES)
    elif task == "smoke":
        timing(modes or MODES, 1, 2)
    else:
        raise SystemExit("choose verify, memory, smoke or time")
