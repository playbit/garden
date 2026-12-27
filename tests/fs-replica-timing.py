#!/usr/bin/env python3
"""Time an edit on one Garden until a program on another has read and checked it.

Two people take turns over the ordinary link, one edit in flight. With no
machine named both guests run on this one. For two machines start
--listen ADDRESS:PORT on the first and --join ADDRESS:PORT on the second.

Each interval is taken on one guest's clock, the reader's for "wake to checked
there" and the writer's for the rest, so no two clocks are compared.
A copy of the link sends one extra frame when the reader has checked the
bytes. Its arrival is an upper bound for the remote read, as in
docs/measurements/project-peer-reads.md.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, suppress
import importlib.util
import json
import math
from pathlib import Path
import re
import select
import shutil
import socket
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
spec = importlib.util.spec_from_file_location("fs_peer", ROOT / "tests/fs-peer.py")
fs_peer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fs_peer)

PROJECT = "project:" + bytes(range(1, 17)).hex()
FAULT = re.compile(r"assert failed|bedrock: cell \d+: fault:|init: FAILED|panic:|fspeer: refused")

ACCEPT = re.compile(r"timing: accept (\d+)\r?\n")
INSTRUMENT = [
    ("sys/fs.g", "  if q.op == fs.RECOVER then {\n", """  if q.op == fs.RECOVER then {
    if q.request.client == 555 then {
      marks = marks + 1
      changed ()
      return fs.Reply { status = fs.Missing }
    }
"""),
    ("sys/fs.g", "global changes int\n", "global changes int\nglobal marks int\n"),
    ("sys/fs/peer.g", "  var heard = 0\n", "  var heard = 0\n  var told = 0\n"),
    ("sys/fs/peer.g", """    if pass == LIVE && history.len != heard then {
      heard = history.len
      if !send tx Frame { op = CHANGED } then break
""", """    if pass == LIVE && (history.len != heard || marks != told) then {
      heard = history.len
      told = marks
      if !send tx Frame { op = CHANGED, index = marks } then break
"""),
    ("sys/fs/transport.g", "    if q.op == peer.CHANGED then news = true\n", """    if q.op == peer.CHANGED then {
      news = true
      marks = q.index
    }
"""),
    ("sys/fs/transport.g", "global news bool\n", """global news bool
global marks int
global told int
global offered MonoTime
global checked int
"""),
    ("sys/fs/transport.g", "      if l.owed == 0 then l.heard = monotime ()\n",
     "      if l.owed == 0 then l.heard = monotime ()\n      offered = monotime ()\n"),
    ("sys/fs/transport.g", "    IDLE => l.theirs = true\n", """    IDLE => l.theirs = true
    99 => {
      let now = monotime ()
      let i = checked
      checked = checked + 1
      print "timing: link " i " " (int offered) " " (int now) "\\n"
    }
"""),
    ("sys/fs/transport.g", "      if head[0] == ACCEPT then l.delay = RETRY\n",
     """      if head[0] == ACCEPT then {
        l.delay = RETRY
        let now = monotime ()
        print "timing: accept " (int now) "\\n"
      }
"""),
    ("sys/fs/transport.g", "    news = false\n", """    news = false
    if marks != told then {
      told = marks
      answer p 99 marks
    }
"""),
]


def together(*calls):
    with ThreadPoolExecutor() as pool:
        return [job.result() for job in [pool.submit(*call) for call in calls]]


def copy_source(tmp, name, edits):
    tree = tmp / name
    shutil.copytree(ROOT / "src", tree)
    for path, anchor, text in edits:
        source = (tree / path).read_text()
        assert source.count(anchor) == 1, (path, anchor)
        (tree / path).write_text(source.replace(anchor, text))
    return tree


def compile_program(tmp, tree, name, program):
    out = tmp / name
    out.mkdir()
    source = out / "app.c"
    with source.open("wb") as file:
        subprocess.run([BUILD / "lang", "build", tree, program], stdout=file, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, out], cwd=ROOT, check=True)
    return "/garden/" + (out / "app.bin").relative_to(ROOT).as_posix()


def build(tmp, queued, size, count, burst):
    def client(role):
        edits = [("tests/replica_timing.g", "const ROLE int = 0", f"const ROLE int = {role}"),
                 ("tests/replica_timing.g", "const SIZE int = 0", f"const SIZE int = {size}"),
                 ("tests/replica_timing.g", "const COUNT int = 64", f"const COUNT int = {count}"),
                 ("tests/replica_timing.g", "const BURST int = 1", f"const BURST int = {burst}")]
        if queued:
            edits.append(("tests/replica_timing.g", "const FLAGS int = std.fs.SYNC", "const FLAGS int = 0"))
        return compile_program(tmp, copy_source(tmp, f"src-{role}", edits), f"role-{role}",
                                        "tests.replica_timing.main")

    tree = copy_source(tmp, "src-link", INSTRUMENT)
    return together((client, 0), (client, 1), (client, 2),
                             (compile_program, tmp, tree, "owner", "sys.fs.peer.main"),
                             (compile_program, tmp, tree, "transport", "sys.fs.transport.main"))


def exactly(sock, n):
    data = b""
    while len(data) < n:
        more = sock.recv(n - len(data))
        assert more, "the other side ended"
        data += more
    return data


def tell(sock, value):
    data = json.dumps(value).encode()
    sock.sendall(struct.pack("<I", len(data)) + data)


def told(sock):
    return json.loads(exactly(sock, struct.unpack("<I", exactly(sock, 4))[0]))


def turn(tmp, programs, count, burst, role, run, wire, control):
    """One guest of one run. The control connection carries names and logs."""
    first = {1: 1000, 2: 2000}
    disk = tmp / f"run-{run}-{role}.img"
    with disk.open("wb") as out:
        out.truncate(256 << 20)
    if role == 1:
        log = fs_peer.fs_local.boot(disk, f"fsids={PROJECT}:100-109", program=programs[0])
        assert "timing: done" in log, log[-3000:]
        a, b = re.search(r"fspeer: author (\d+) (\d+)", log).groups()
        seed = f"{int(a):016x}{int(b):016x}"
        tell(control, seed)
    else:
        seed = told(control)
    write, read = first[role], first[3 - role]
    grants = (f"{'send' if role == 1 else 'pull'},1,100-109,{seed}"
              f"+send,1,{write}-{write + 9},self+pull,1,{read}-{read + 9},peer")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="fst-") as sockets, ExitStack() as stack:
        vm, sock, console = fs_peer.start_peer(
            stack, Path(sockets) / "peer", disk,
            f"console=hvc0 share=garden fs=0 peer=1 fsclient=2 first=3 fsids={PROJECT}:{write}-{write + 9} "
            f"fspeer={grants} -- {programs[3]} {programs[4]} {programs[role]} /apps/init.bin")
        until, sent, theirs = time.monotonic() + 15, False, None
        log = ""
        checked = 0
        while theirs is None or not sent:
            assert time.monotonic() < until, log[-4000:]
            if time.monotonic() > checked:
                checked = time.monotonic() + .2
                last, log = log, console.read_text(errors="replace")
                if log != last:
                    until = time.monotonic() + 15
                assert vm.poll() is None and not FAULT.search(log), log[-4000:]
                # The seed's three records are the left side's first.
                accepts = count * burst + (3 if role == 1 else 0)
                # One side at a time, or both block in a full socket.
                if not sent and (role == 1 or theirs is not None) and "timing: done" in log and len(ACCEPT.findall(log)) == accepts and len(re.findall(r"timing: link \d+ .*\n", log)) == count:
                    tell(control, log)
                    sent = True
                    if theirs is not None:
                        break  # the other side is done and may close
            for ready in select.select([sock, wire, control], [], [], .1)[0]:
                if ready is control:
                    theirs = told(control)
                    continue
                data = ready.recv(65536)
                assert data, log[-4000:]
                (wire if ready is sock else sock).sendall(data)
        return log if role == 1 else theirs, theirs if role == 1 else log


def ending(ends, call, *args):
    """End the other side too when this one fails."""
    try:
        return call(*args, *ends)
    except BaseException:
        for end in ends:
            with suppress(OSError):
                end.shutdown(socket.SHUT_RDWR)
        raise


def echo(wire, first):
    """The relays' own round trip, before any guest starts."""
    times = []
    for _ in range(40):
        if first:
            began = time.perf_counter()
            wire.sendall(b"e")
            exactly(wire, 1)
            times.append((time.perf_counter() - began) * 1000)
        else:
            wire.sendall(exactly(wire, 1))
    return times


def ranks(values):
    values = sorted(values)
    return [values[math.ceil(p * len(values)) - 1] for p in (.5, .95, .99)] + [values[-1]]


def rows(log, kind, fields, count):
    found = re.findall(rf"timing: {kind} (\d+)" + r" (\d+)" * fields + r"\r?\n", log)
    table = {int(row[0]): [int(v) / 1e6 for v in row[1:]] for row in found}
    assert sorted(table) == list(range(count)), (kind, sorted(table))
    return table


def report(runs, echoes, count, burst):
    print("Interval, ms                              n     p50      p95      p99      max")
    def line(name, values):
        print(f"{name:38} {len(values):4} " + " ".join(f"{v:8.3f}" for v in ranks(values)))
    line("Relay echo, no guest", echoes)
    for side, way in enumerate(("left to right", "right to left")):
        cold, table = [], {}
        for logs in runs:
            edits, link, reads = rows(logs[side], "edit", 3, count), rows(logs[side], "link", 2, count), rows(logs[1 - side], "read", 2, count)
            accepts = [int(v) / 1e6 for v in ACCEPT.findall(logs[side])[-count * burst:]]
            for k in range(count):
                start, ready, saved = edits[k]
                offered, checked = link[k]
                accepted = accepts[(k + 1) * burst - 1]
                assert start < ready < saved and start < offered < accepted and offered < checked, k
                sample = {"look up, replace, write": ready - start, "close": saved - ready,
                          "start to offered": offered - start, "start to durable there": accepted - start,
                          "start to read there": checked - start, "wake to checked there": reads[k][1] - reads[k][0]}
                if k == 0:
                    cold.append(sample["start to read there"])
                    continue
                for name, value in sample.items():
                    table.setdefault(name, []).append(value)
        print(way)
        for name, values in table.items():
            line("  " + name, values)
        print("  first edit after boot, start to read there: " + " ".join(f"{v:.3f}" for v in cold))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--listen", metavar="ADDRESS:PORT")
    parser.add_argument("--join", metavar="ADDRESS:PORT")
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--size", type=int, default=0, metavar="BYTES", help="instead of 5, 32, 64 and 96 bytes in turn")
    parser.add_argument("--burst", type=int, default=1, help="saves in each turn, timed from the first to the last")
    parser.add_argument("--queued", action="store_true", help="close without waiting for the writer's disk")
    options = parser.parse_args()
    count = 64 if options.burst == 1 else 16  # a filesystem holds 1,024 saves
    assert 1 <= options.burst <= 24
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="fstiming-") as path, ExitStack() as stack:
        tmp = Path(path)
        programs = build(tmp, options.queued, options.size, count, options.burst)
        address = options.listen or options.join
        if address:
            host, port = address.rsplit(":", 1)
            if options.listen:
                server = stack.enter_context(socket.create_server((host, int(port))))
                server.settimeout(60)
                ends = [server.accept()[0] for _ in range(2)]
            else:
                ends = []
                until = time.monotonic() + 60
                while len(ends) < 2:
                    try:
                        ends.append(socket.create_connection((host, int(port)), timeout=5))
                    except OSError:
                        assert time.monotonic() < until, "nobody listens there"
                        time.sleep(.2)
            for end in ends:
                stack.enter_context(end)
                end.settimeout(None)
                end.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            sides = [(1 if options.listen else 2, ends)]
        else:
            wires, controls = socket.socketpair(), socket.socketpair()
            for end in wires + controls:
                stack.enter_context(end)
            sides = [(role, (wires[role - 1], controls[role - 1])) for role in (1, 2)]

        echoes = together(*[(echo, ends[0], role == 1) for role, ends in sides])[0]
        runs = [together(*[(ending, ends, turn, tmp, programs, count, options.burst, role, run) for role, ends in sides])[0]
                for run in range(options.runs)]
        if sides[0][0] == 1:
            report(runs, echoes, count, options.burst)


if __name__ == "__main__":
    main()
