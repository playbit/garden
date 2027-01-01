#!/usr/bin/env python3
"""Exercise playbit.host/1 (docs/hosting.md) with real workers.

python3 tests/firecracker/service.py [--vmm PROGRAM] [--kvm] [--bundle DIR] [CASE...]
python3 tests/firecracker/service.py [--vmm PROGRAM] [--kvm] --serve

--serve keeps a service up for other clients and prints its socket. Every
client here connects as the AP does, and names an account. On a Mac the
VMs are standin.swift's and the units systemd.py's. On Linux run it as root
with --vmm firecracker, and --kvm where there is no Nitro: systemd is the
real one then.
"""
import argparse
import asyncio
import contextlib
import fcntl
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time
import types

from test import ROOT, build_standin, check

PROGRAMS = ROOT / "_build/firecracker/programs"
sys.path.insert(0, str(ROOT / "host/firecracker"))
import boots  # noqa: E402
import hosting  # noqa: E402
from hosting import *  # noqa: E402, F403

START, STARTED = 11, 126  # cell/agent.h
LIVE = (1, 2, 4)  # SYS_CELL_STATE_RUNNABLE, WAITING and PAUSED
ALICE, BOB = bytes(range(0x10, 0x20)), bytes(range(0x20, 0x30))  # garden-ap's fixtures
SMALL = 256 << 20


class Allocation:
    def __init__(self, data):
        (self.id, self.boot, self.request, self.size, self.system, self.state, self.reason, self.vcpus, self.flags, self.memory,
         self.created, self.ready, self.deadline, self.ended, self.vcpu_ms, self.byte_s) = \
            hosting.ALLOCATION_RECORD.unpack(data)

    def __repr__(self):
        return str(vars(self))


class Launch:
    def __init__(self, data):
        (self.allocation, self.boot, self.request, self.state, self.evidence, self.cell, _, self.incarnation, self.code,
         self.flags, self.accepted, self.ended) = hosting.LAUNCHED_RECORD.unpack(data)
        self.output = None

    def __repr__(self):
        return str(vars(self))


# The service, but it dies at a ledger transition: before it or right after.
DYING = """
import os, runpy, sys
bundle, name, when = sys.argv[1:4]
sys.path.insert(0, bundle)
import ledger
real = getattr(ledger.Ledger, name)
def dies(*args, **words):
    if when == "after":
        real(*args, **words)
    os._exit(9)
setattr(ledger.Ledger, name, dies)
sys.argv = [bundle + "/service.py", *sys.argv[4:]]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
KINDS = {ALLOCATION: Allocation, LAUNCHED: Launch, OUTPUT: bytes}


class Client:
    """One stream, as the AP opens it for an account."""

    def __init__(self, bench, account=ALICE):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.settimeout(90)
        self.s.connect(str(bench.path))
        self.s.sendall(b"\x01" + account)
        self.opened = self.s.recv(1)

    def send(self, kind, *fields):
        self.s.sendall(hosting.record(kind, hosting.REQUESTS[kind].pack(*fields)))

    def exactly(self, size):
        data = b""
        while len(data) < size:
            part = self.s.recv(size - len(data))
            if not part:
                raise EOFError(data)
            data += part
        return data

    def read(self):
        kind, size = struct.unpack("<II", self.exactly(8))
        return kind, self.exactly(size)

    def answer(self):
        """(result, the records before DONE)."""
        got = []
        while True:
            kind, data = self.read()
            if kind == DONE:
                return hosting.DONE_RECORD.unpack(data)[1], got
            got.append(KINDS[kind](data))

    def ask(self, kind, *fields):
        self.send(kind, *fields)
        return self.answer()

    def acquire(self, request, size=b"small", system=b"worker", seconds=120):
        result, got = self.ask(ACQUIRE, request, size, system, seconds, 0)
        return result, got[-1] if got else None

    def launch(self, a, request, start):
        return outcome(self.ask(LAUNCH, a.id, a.boot, request, start))

    def outcome(self, a, request):
        return outcome(self.ask(OUTCOME, a.id, request))

    def inspect(self, a):
        result, got = self.ask(INSPECT, a.id)
        return result or got[0]

    def release(self, a):
        result, got = self.ask(RELEASE, a.id)
        return result or got[-1]

    # The guest's own records, after CONNECT.

    def guest(self, kind, payload=b""):
        self.s.sendall(hosting.record(kind, payload))
        got = []
        while not got or got[-1][0] not in (101, 107, 108):
            got.append(self.read())
        return got

    def push(self, program):
        return self.guest(10, struct.pack("<QQ", len(program), 0) + program)

    def close(self):
        self.s.close()


def outcome(answer):
    result, got = answer
    if result:
        return result
    launch = next(r for r in reversed(got) if isinstance(r, Launch))
    launch.output = got[-1] if isinstance(got[-1], bytes) else None
    return launch


def start(program, label=b"job", flags=0):
    return hashlib.sha256(program).digest() + struct.pack("<II", flags, 0) + label.ljust(232, b"\0")


def printed(launch):
    """The text of the last lines of struct sys_log_chunk."""
    chunks = (launch.output[at:at + 272] for at in range(16, len(launch.output), 272))
    return b"".join(c[12:12 + struct.unpack_from("<I", c, 8)[0]] for c in chunks).decode()


def request():
    return os.urandom(16)


class Bench:
    def __init__(self, tmp, args):
        self.home, self.path, self.args = tmp / "h", tmp / "ap", args
        self.env, self.service = dict(os.environ), None
        if sys.platform == "darwin":
            (tmp / "bin").mkdir()
            (tmp / "units").mkdir()
            for name in ("systemd-run", "systemctl"):
                (tmp / "bin" / name).symlink_to(Path(__file__).with_name("systemd.py"))
            self.env.update(PATH=f"{tmp / 'bin'}:{self.env['PATH']}", STANDIN_UNITS=str(tmp / "units"))
        worker = {"initramfs": "service.cpio", "line": "gateway=0 first=1 -- /gateway /start", "port": "agent"}
        self.config = {
            "vcpus": 3, "memory": 4 << 30, "retain": 86400,
            "sizes": {"small": {"vcpus": 1, "memory": SMALL}, "build": {"vcpus": 1, "memory": 2 << 30}},
            "systems": {"worker": worker, "broken": dict(worker, line="-- /none"),
                        "mute": dict(worker, line="-- /gateway"),
                        "compiler": {"initramfs": "compiler.cpio", "line": "peer=0 first=1 -- /batch /first", "port": "peer"}},
            "accounts": {ALICE.hex(): {"workers": 2, "daily": 100, "seconds": 600},
                         BOB.hex(): {"workers": 3, "daily": 100, "seconds": 600}},
            "run": ["--firecracker", str(args.vmm)] + (["--kvm"] if args.kvm else [])}
        self.start()

    def start(self, dies=None):
        (self.home.parent / "config").write_text(json.dumps(self.config))
        program = ["-c", DYING, str(self.args.bundle), *dies] if dies else [self.args.bundle / "service.py"]
        self.service = subprocess.Popen([sys.executable, *program, self.home, self.home.parent / "config", self.path],
                                        env=self.env, start_new_session=True)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            with contextlib.suppress(OSError):
                Client(self).close()
                return
            time.sleep(.02)
        sys.exit("FAIL the service does not listen")

    def refused(self):
        """What a service says that does not start with this configuration."""
        (self.home.parent / "config").write_text(json.dumps(self.config))
        end = subprocess.run([sys.executable, self.args.bundle / "service.py", self.home, self.home.parent / "config", self.path],
                             env=self.env, capture_output=True, text=True, timeout=30)
        return end.stderr if end.returncode == 1 else ""

    def kill(self):
        self.service.kill()
        self.service.wait()

    def clean(self):
        for account in (ALICE, BOB):
            with contextlib.suppress(OSError, EOFError):
                c = Client(self, account)
                for a in c.ask(LIST)[1]:
                    if a.state != ENDED:
                        c.release(a)
        self.kill()

    def run(self, a):
        return self.home / a.id.hex() / "r"

    def alive(self, a):
        return bool(boots.running(self.run(a)) or boots.orphan(self.run(a)))

    def unit(self, a, *verb):
        return subprocess.run(["systemctl", *verb, f"garden-{a.id.hex()}.service"], env=self.env, capture_output=True, text=True)

    def program(self, name):
        return (PROGRAMS / f"tests.{name}.bin").read_bytes()

    def worker(self, account=ALICE, **how):
        c = Client(self, account)
        result, a = c.acquire(request(), **how)
        check("a worker is ready", result == OK and a.state == READY and a.boot != bytes(16), (result, a))
        return c, a

    def give(self, a, *names, account=ALICE):
        agent = Client(self, account)
        check("its agent stream opens", agent.ask(CONNECT, a.id, a.boot, AGENT, 0) == (OK, []), a)
        for name in names:
            check(f"it takes {name}", agent.push(self.program(name))[-1][0] == 107, name)
        return agent


    def age(self, a, by):
        """Make its record so many ms older."""
        with contextlib.closing(sqlite3.connect(self.home / "ledger", timeout=10)) as db, db:
            db.execute("UPDATE allocations SET created = created - ? WHERE id = ?", (by, a.id))

    def agent(self, a):
        """The boot's own agent stream, which no client of the service has."""
        guest = Client.__new__(Client)
        guest.s = socket.socket(socket.AF_UNIX)
        guest.s.settimeout(30)
        guest.s.connect(str(self.run(a) / "agent.sock"))
        return guest

    def incarnation(self, a, name="ping.main"):
        """Start a program behind the service's back. What it gets tells how
        many cells this life of the guest made before."""
        guest = self.agent(a)
        said = guest.guest(START, start(self.program(name)))
        guest.close()
        target = next(data for kind, data in said if kind == STARTED)
        return struct.unpack("<IIQ", target)[::2]


def until(what, true, seconds=15):
    deadline = time.monotonic() + seconds
    while not true():
        if time.monotonic() > deadline:
            check(what, False, f"not in {seconds} s")
        time.sleep(.02)
    check(what, True, "")


def together(*works):
    """Run them at once, and give what each returned."""
    results, gate = [None] * len(works), threading.Barrier(len(works))

    def run(i, work):
        gate.wait()
        results[i] = work()

    threads = [threading.Thread(target=run, args=pair) for pair in enumerate(works)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return results


def cells(agent):
    """The live cells of a guest: {index: (incarnation, name)}."""
    live = {}
    for kind, data in agent.guest(5)[:-1]:
        index, state, _, _, _, incarnation, name = struct.unpack_from("<IIqQQQ192s", data)
        if state in LIVE:
            live[index] = incarnation, hosting.text(name)
    return live


def idle(bench, account=ALICE):
    """Everything came back: no unit, no VM and the whole of the capacity."""
    c = Client(bench, account)
    result, got = c.ask(LIST)
    check("all its workers have ended", result == OK and all(a.state == ENDED for a in got), got)
    for a in got:
        check("no VM or store of it is left", not bench.alive(a) and not (bench.run(a).parent / "store").exists(), a)
    c.close()


def use(bench):
    """The whole of an ordinary use, from the request to the record of it."""
    c, one = Client(bench), request()
    began = time.monotonic()
    c.send(ACQUIRE, one, b"small", b"worker", 120, 0)
    kind, data = c.read()
    first = Allocation(data)
    check("an allocation is named before it is ready", kind == ALLOCATION and first.state == BOOTING
          and time.monotonic() - began < .5, first)
    result, got = c.answer()
    a = got[-1]
    check("and is ready with a boot of its own", result == OK and a.id == first.id and a.state == READY, a)
    print(f"      in {time.monotonic() - began:.2f} s")
    check("the same request is the same allocation", Client(bench).acquire(one)[1].id == a.id, a)
    check("with another duration it is refused", Client(bench).acquire(one, seconds=60) == (E_CHANGED, None), "")
    agent = bench.give(a, "hello.main")
    job, ask = start(bench.program("hello.main")), request()
    done = c.launch(a, ask, job)
    check("Hello ran once, to the end", done.state == COMPLETED and done.evidence == WATCHED and done.code == 0
          and "hello from cell" in printed(done), done)
    again = Client(bench).launch(a, ask, job)
    check("the same launch is observed, not repeated",
          vars(again) == vars(done) and [r[0] for r in agent.guest(5)].count(102) == 3, again)
    check("with other inputs it is refused", c.launch(a, ask, start(b"else")) == E_CHANGED, "")
    check("a disposable worker takes one launch", c.launch(a, request(), job) == E_SPENT, "")
    for kind, what in ((8, "halt"), (11, "start"), (17, "activate"), (13, "unpin"), (33, "set up an account")):
        said = agent.guest(kind)
        check(f"its stream does not {what}", said == [(108, struct.pack("<IIII", kind, 0, 1, 0))], said)
    os.truncate(bench.run(a) / "console.log", 4 << 20)  # it printed a lot
    end = c.release(a)
    check("a release ends it", end.state == ENDED and end.reason == RELEASED and not bench.alive(a), end)
    check("and its streams", agent.s.recv(1) == b"", "")
    check("a second release says the same", Client(bench).release(a).ended == end.ended, end)
    span = end.ended - end.ready
    check("a little of its console is kept", (bench.run(a) / "console.log").stat().st_size == 64 << 10, "")
    check("the use is counted once, from ready to released", 0 < span < 60000 and end.vcpu_ms == span
          and end.byte_s == SMALL * span // 1000, end)
    kept = Client(bench).outcome(a, ask)
    check("the result outlives the worker", vars(kept) == vars(done), kept)
    check("the request gives its end, not another worker", Client(bench).acquire(one)[1].state == ENDED, "")
    idle(bench)


def crowd(bench):
    """Many clients at once, more than one parent and one account can have."""
    one = request()
    same = together(*[lambda: Client(bench).acquire(one) for _ in range(6)])
    check("six clients with one request get one worker", {(r, a and a.id) for r, a in same} == {(OK, same[0][1].id)}, same)
    got = together(*[lambda: Client(bench).acquire(request()) for _ in range(4)])
    check("an account gets no more than its share", sorted(r for r, _ in got) == [OK, E_LIMIT, E_LIMIT, E_LIMIT], got)
    got = together(*[lambda: Client(bench, BOB).acquire(request()) for _ in range(4)])
    check("and the parent no more than it has", sorted(r for r, _ in got) == [OK, E_BUSY, E_BUSY, E_BUSY], got)
    c = Client(bench)
    for what, how in (("size", dict(size=b"none")), ("system", dict(system=b"none")), ("time", dict(seconds=601)),
                      ("time of none", dict(seconds=0))):
        check(f"another {what} is refused", c.acquire(request(), **how) == (E_REFUSED, None), what)
    live = [a for a in c.ask(LIST)[1] if a.state == READY]
    ends = together(*[lambda a=a: Client(bench).release(a) for a in live for _ in range(3)])
    check("three releases of each at once end each once", len({(e.id, e.ended) for e in ends}) == 2, ends)
    check("what they had is free for others", Client(bench, BOB).acquire(request())[0] == OK
          and c.acquire(request())[0] == OK, "")


def daily(bench):
    """An account has so many workers in 24 hours, whatever became of them."""
    bench.kill()
    del bench.config["accounts"][BOB.hex()]["daily"]
    said = bench.refused()
    check("a service without the limit of an account does not start", f"{BOB.hex()} needs a whole number as daily" in said, said)
    for account in bench.config["accounts"].values():
        account["daily"] = 3
    bench.start()
    c, one = Client(bench), request()
    a = c.acquire(one)[1]
    check("a request that is refused", c.acquire(request(), size=b"none")[0] == E_REFUSED, "")
    c.release(a)
    check("and one that is repeated do not count", c.acquire(one)[1].id == a.id, "")
    check("one that fails does", c.release(c.acquire(request(), system=b"broken")[1]).reason == FAILED, "")
    got = together(*[lambda: Client(bench).acquire(request()) for _ in range(5)])
    check("of five at once the last of the day gets a worker", sorted(r for r, _ in got) == [OK] + [E_LIMIT] * 4, got)
    last = next(a for r, a in got if r == OK)
    c.release(last)
    check("with none left running it is still the last", c.acquire(request()) == (E_LIMIT, None), "")
    check("what it had can be asked for", c.acquire(one)[1].id == a.id and c.inspect(last).state == ENDED, "")
    check("another account has its own", Client(bench, BOB).acquire(request())[0] == OK, "")
    bench.kill()
    bench.start()
    check("a new service counts on", Client(bench).acquire(request()) == (E_LIMIT, None), "")
    bench.age(a, 23 * 3600_000)
    check("23 hours later too", Client(bench).acquire(request()) == (E_LIMIT, None), "")
    bench.age(a, 3600_000)
    got = together(*[lambda: Client(bench).acquire(request()) for _ in range(3)])
    check("after 24 hours there is one more", sorted(r for r, _ in got) == [OK, E_LIMIT, E_LIMIT], got)


def accounts(bench):
    """One account cannot tell another's worker from none."""
    check("an unknown account is turned away", Client(bench, bytes(16)).opened == b"\x43", "")
    one = request()
    c, bob = Client(bench), Client(bench, BOB)
    _, a = c.acquire(one)
    job, ask = start(bench.program("hello.main")), request()
    bench.give(a, "hello.main")
    c.launch(a, ask, job)
    for what, kind, rest in (("inspect", INSPECT, ()), ("release", RELEASE, ()), ("launch in", LAUNCH, (a.boot, ask, job)),
                             ("read the result of", OUTCOME, (ask,)), ("connect to", CONNECT, (a.boot, AGENT, 0))):
        his, none = bob.ask(kind, a.id, *rest), bob.ask(kind, bytes(16), *rest)
        check(f"to {what} it is as if it were none", his == none == (E_NONE, []), his)
    check("and it is not in the other's list", bob.ask(LIST) == (OK, []), "")
    check("nor harmed", c.inspect(a).state == READY, "")
    check("the same request ID is another's own", bob.acquire(one)[1].id != a.id, "")
    many = [Client(bench) for _ in range(9)]
    check("an account has eight streams at most", many[-1].opened == b"\x44" and many[0].opened == b"\x41",
          [m.opened for m in many])
    check("and leaves the others theirs", Client(bench, BOB).opened == b"\x41", "")
    for m in many:
        m.close()
    for raw in (b"\x09\0\0\0\0\0\0\0", b"\x03\0\0\0\x01\0\0\0x", b"\x01\0\0\0\xff\xff\xff\xff"):
        until("its streams are free again", lambda: Client(bench).opened == b"\x41")
        bad = Client(bench)
        bad.s.sendall(raw)
        check("a malformed record ends its stream", bad.s.recv(99) in (
            b"", record(DONE, hosting.DONE_RECORD.pack(raw[0], E_MALFORMED))) and bad.s.recv(1) == b"", raw)


def failed(bench):
    """A boot that fails, or is given up, leaves nothing and costs nothing."""
    result, a = Client(bench).acquire(request(), system=b"broken")
    check("a system that cannot start fails", result == OK and a.state in (STOPPING, ENDED) and a.reason == FAILED, a)
    c = Client(bench)
    c.send(ACQUIRE, request(), b"small", b"worker", 60, 0)
    a = Allocation(c.read()[1])
    end = Client(bench).release(a)
    check("a worker can be released before it is ready", end.state == ENDED and end.reason == RELEASED, end)
    check("and used nothing", (end.vcpu_ms, end.byte_s) == (0, 0), end)
    check("who waited for it hears so", c.answer()[1][-1].state in (STOPPING, ENDED), "")
    idle(bench)


def expiry(bench):
    short = 45 if bench.args.kvm else 4  # nested, a boot takes some of it
    c, a = bench.worker(seconds=short)
    agent = bench.give(a)
    began = time.monotonic()
    check("the deadline ends its streams", agent.s.recv(1) == b"" and time.monotonic() - began < short, "")
    until("and the worker", lambda: c.inspect(a).state == ENDED, 60)
    end = c.inspect(a)
    check("which used no more than its time", end.reason == EXPIRED and end.ended <= end.deadline
          and end.vcpu_ms <= short * 1000, end)
    log = (bench.run(a) / "console.log").read_text(errors="replace")
    check("and halted in order", "bedrock: halt" in log, log)

    # Now with nobody there who would keep to it.
    c, a = bench.worker(seconds=short)
    bench.kill()
    time.sleep(max(0, a.deadline / 1000 - time.time()) - .5)
    check("a worker outlives its service", bench.alive(a), "")
    until("not its deadline", lambda: not bench.alive(a))
    print(f"      gone {time.time() - a.deadline / 1000:.2f} s after it")
    bench.start()
    until("a new service finds it ended", lambda: Client(bench).inspect(a).state == ENDED)
    end = Client(bench).inspect(a)
    check("by its deadline", end.reason == EXPIRED and end.vcpu_ms <= short * 1000, end)
    idle(bench)


def stuck(bench):
    """At the deadline nobody can halt the guest: the service is gone, and run.py and the VM do nothing.
    Systemd wakes run.py to end it, and that kills the VM after 10 s. The stand-in kills both after 15."""
    _, a = bench.worker(seconds=45 if bench.args.kvm else 4)
    bench.kill()
    for who in ("vm_pid", "runner_pid"):
        os.kill(boots.state(bench.run(a))[who], signal.SIGSTOP)
    until("the unit's end takes the VM with it", lambda: not bench.alive(a), 75)
    after = time.time() - a.deadline / 1000
    check(f"{after:.1f} s after the deadline", 9 < after < 20, after)
    bench.start()
    until("a new service finds it ended", lambda: Client(bench).inspect(a).state == ENDED)
    check("by its deadline", Client(bench).inspect(a).ended <= a.deadline, "")
    idle(bench)


def runner(bench):
    """run.py dies. It is what would halt the guest and hold its sockets."""
    c, a = bench.worker()
    pid = boots.state(bench.run(a))["runner_pid"]
    os.kill(pid, signal.SIGKILL)
    until("the VM goes with its runner", lambda: not bench.alive(a))
    until("and its capacity comes back", lambda: c.inspect(a).state == ENDED)
    check("it was lost", c.inspect(a).reason == LOST, c.inspect(a))
    # A configuration that no longer has the worker's system.
    c, a = bench.worker()
    systems = bench.config["systems"]
    systems["renamed"] = systems.pop("worker")
    bench.kill()
    bench.start()
    check("a service goes on with a worker whose system is gone", Client(bench).inspect(a).state == READY, "")
    check("which can be used", Client(bench).ask(CONNECT, a.id, a.boot, AGENT, 0) == (OK, []), "")
    check("and released", Client(bench).release(a).reason == RELEASED, "")
    systems["worker"] = systems.pop("renamed")
    bench.kill()
    bench.start()
    c, a = bench.worker()
    pid = boots.state(bench.run(a))["runner_pid"]
    bench.kill()
    os.kill(pid, signal.SIGKILL)
    until("so it does with no service", lambda: not bench.alive(a))
    bench.start()
    until("which finds out when it is back", lambda: Client(bench).inspect(a).state == ENDED)
    check("that it was lost", Client(bench).inspect(a).reason == LOST, "")

    # The parent loses power: every process, and what systemd knew of the unit.
    c, a = bench.worker()
    bench.kill()
    went = time.time() * 1000
    if sys.platform == "darwin":
        unit = Path(bench.env["STANDIN_UNITS"]) / f"garden-{a.id.hex()}.service"
        os.kill(json.loads(unit.read_text())["pid"], signal.SIGKILL)
        os.kill(boots.state(bench.run(a))["runner_pid"], signal.SIGKILL)
        until("its VM is alone", lambda: boots.orphan(bench.run(a)))
        os.kill(boots.orphan(bench.run(a)), signal.SIGKILL)
        unit.unlink()
    else:
        bench.unit(a, "kill", "--signal=KILL")
        until("systemd has it as failed", lambda: "failed" in bench.unit(a, "is-active").stdout)
        bench.unit(a, "reset-failed")
    time.sleep(4)
    bench.start()
    until("a parent that was off gives its workers up", lambda: Client(bench).inspect(a).state == ENDED)
    end = Client(bench).inspect(a)
    check("and counts none of the time it was off", end.reason == LOST and end.ended <= went
          and end.vcpu_ms == end.ended - end.ready, (went, end))
    idle(bench)


def ended(bench):
    """The guest ends without a RELEASE."""
    c, a = bench.worker()
    bench.agent(a).s.sendall(hosting.record(8))  # AGENT_HALT
    until("a guest that halts is found", lambda: c.inspect(a).state == ENDED)
    check("to have ended by itself", c.inspect(a).reason == GUEST, c.inspect(a))
    check("a release after that keeps the reason", c.release(a).reason == GUEST, "")
    idle(bench)


def crashes(bench, *names):
    """The service dies at every transition of the ledger, before and after it."""
    c, a = bench.worker()
    bench.give(a, "ping.main")
    _, base = bench.incarnation(a)
    c.release(a)
    program = start(bench.program("ping.main"))
    # What the launch is known as afterwards, and how often it ran.
    known = {("dispatch", "after"): (UNKNOWN, 0, 0), ("started", "before"): (UNKNOWN, 0, 1),
             ("started", "after"): (COMPLETED, INSPECTED, 1), ("settle", "before"): (COMPLETED, INSPECTED, 1)}
    for name in names:
        for when in ("before", "after"):
            bench.kill()
            bench.start(dies=(name, when))
            one, ask = request(), request()

            def steps():
                a = launch = None
                try:
                    a = Client(bench).acquire(one)[1]
                    bench.give(a, "ping.main").close()
                    launch = Client(bench).launch(a, ask, program)
                    Client(bench).release(a)
                except (OSError, EOFError):
                    pass
                return a, launch

            with open(os.devnull, "w") as null, contextlib.redirect_stdout(null):
                steps()
            check(f"it dies {when} {name}", bench.service.wait(20) == 9, "")
            bench.start()
            c = Client(bench)
            result, a = c.acquire(one)
            mine = [b for b in c.ask(LIST)[1] if b.request == one]
            check("  the request has one worker", result == OK and len(mine) == 1 and mine[0].id == a.id, mine)
            if (name, when) == ("acquire", "after"):
                check("  which was given up, since nobody can say if it was starting", a.reason == FAILED, a)
                c.release(a)
                idle(bench)
                continue
            if name in ("close", "freed"):
                launch, runs = c.outcome(a, ask), 1
            else:
                with open(os.devnull, "w") as null, contextlib.redirect_stdout(null):
                    guest = bench.give(a, "ping.main")
                launch = c.launch(a, ask, program)
                # One that still runs has its slot, and the one to count by would get another.
                until("  its program is over", lambda: all(name[0] == "/" for _, name in cells(guest).values()), 60)
                runs = bench.incarnation(a)[1] - base
            want = known.get((name, when), (COMPLETED, WATCHED, 1))
            check(f"  its launch is {want}", (launch.state, launch.evidence, runs) == want, (launch, runs))
            check("  and it ends once", c.release(a).state == ENDED, "")
            idle(bench)


def late(bench):
    """The stand-in's systemd-run takes a while, and the service is gone by then."""
    if sys.platform != "darwin":
        print("     skipped: systemd is the real one")
        return
    (bench.home.parent / "units/slow").write_text("2")
    c = Client(bench)
    c.send(ACQUIRE, one := request(), b"small", b"worker", 60, 0)
    a = Allocation(c.read()[1])
    time.sleep(.5)
    bench.kill()
    bench.start()
    until("a worker nobody saw start is given up", lambda: Client(bench).inspect(a).state == ENDED)
    time.sleep(3)
    check("and cannot start late", not bench.alive(a) and Client(bench).inspect(a).reason == FAILED, "")
    # Nor does a late start move the deadline when no service comes back.
    (bench.home.parent / "units/slow").write_text("4")
    c = Client(bench)
    for seconds in (3, 8):
        c.send(ACQUIRE, request(), b"small", b"worker", seconds, 0)
        a = Allocation(c.read()[1])
        c = Client(bench)
    began = time.time()
    time.sleep(.5)
    bench.kill()
    first = [b for b in bench.home.iterdir() if b.is_dir() and b.name != a.id.hex() and not (b / "r").exists()]
    check("two starts are under way", len(first) == 1, first)
    until("the one with time left starts", lambda: bench.alive(a))
    until("and ends", lambda: not bench.alive(a))
    check("at its deadline", time.time() - began < 9.5, time.time() - began)
    check("the other never starts", not (first[0] / "r").exists(), "")
    (bench.home.parent / "units/slow").unlink()
    bench.start()
    until("the service finds that out", lambda: Client(bench).inspect(a).state == ENDED)
    check("and why", Client(bench).inspect(a).reason in (FAILED, EXPIRED), Client(bench).inspect(a))
    idle(bench)


def finish(agent):
    """End cell_stop's child, which ends cell_stop with 0."""
    until("the program has started its own", lambda: len(cells(agent)) == 4)
    child, incarnation = max((i, n) for i, (n, name) in cells(agent).items() if name[0] != "/")
    done = agent.guest(4, struct.pack("<IIQ", child, 0, incarnation))[-1]
    check("its cell can be stopped", done == (107, struct.pack("<IIq", 4, 0, 0)), done)


def replies(bench):
    """A client that lost its answer, and a service that lost its watch."""
    job, ask = start(bench.program("cell_stop.main")), request()
    c, a = bench.worker()
    agent = bench.give(a, "cell_stop.main", "ping.main")
    c.send(LAUNCH, a.id, a.boot, ask, job)
    while (launch := Launch(c.read()[1])).state != PENDING or not launch.incarnation:
        pass
    c.close()
    time.sleep(.3)
    check("a client goes and its program stays", len(cells(agent)) >= 3, cells(agent))
    more = [Client(bench) for _ in range(2)]
    more[0].send(OUTCOME, a.id, ask)
    more[1].send(LAUNCH, a.id, a.boot, ask, job)
    time.sleep(.3)
    finish(agent)
    ends = [outcome(m.answer()) for m in more]
    check("two others hear of its one end", all(e.state == COMPLETED and e.evidence == WATCHED and e.code == 0
          and e.incarnation == launch.incarnation and "cell_stop: ok" in printed(e) for e in ends), ends)
    Client(bench).release(a)

    c, a = bench.worker()
    agent = bench.give(a, "ping.main")
    ask, job = request(), start(bench.program("ping.main"))
    c.send(LAUNCH, a.id, a.boot, ask, job)
    c.close()  # before any answer
    end = Client(bench).launch(a, ask, job)
    check("a request sent again after silence ran once", end.state == COMPLETED
          and bench.incarnation(a)[1] == end.incarnation + 1, end)
    Client(bench).release(a)

    for reused in (False, True):
        c, a = bench.worker()
        agent = bench.give(a, "cell_stop.main", "ping.main")
        ask, job = request(), start(bench.program("cell_stop.main"))
        c.send(LAUNCH, a.id, a.boot, ask, job)
        while (launch := Launch(c.read()[1])).state != PENDING or not launch.incarnation:
            pass
        bench.kill()
        guest = bench.agent(a)
        finish(guest)
        until("its program ends unwatched", lambda: len(cells(guest)) == 2)
        if reused:
            while bench.incarnation(a)[0] != launch.cell:
                pass
            until("its slot has had another cell", lambda: len(cells(guest)) == 2)
        guest.close()
        bench.start()
        end = Client(bench).outcome(a, ask)
        check("the guest still knows how", end.state == COMPLETED and end.evidence == INSPECTED and end.code == 0
              and "cell_stop: ok" in printed(end), end)
        check("and asking again does not change it or start it",
              vars(Client(bench).launch(a, ask, job)) == vars(end), end)
        Client(bench).release(a)

    c, a = bench.worker()
    bench.give(a, "cell_stop.main")
    c.send(LAUNCH, a.id, a.boot, ask := request(), start(bench.program("cell_stop.main")))
    while Launch(c.read()[1]).state != PENDING:
        pass
    end = Client(bench).release(a)
    check("a worker released under its program halts in order", end.reason == RELEASED, end)
    check("which does not make the program's end known", c.answer()[1][-1].state == UNKNOWN, "")
    c, a = bench.worker()
    end = c.launch(a, request(), start(b"never pushed"))
    check("a program the guest does not have is refused", end.state == REFUSED and end.code != 0, end)
    for flags in (1, 2, 8, 16, 32, 64, 128):
        check(f"flag {flags} is not the client's to set", c.launch(a, request(), start(b"x", flags=flags)) == E_REFUSED, "")


def provider_of(bundle):
    spec = importlib.util.spec_from_file_location("provider", bundle / "service.py")
    provider = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(provider)
    return provider


async def revoked(bundle):
    """What reaches a guest of bytes that came together with the end of their stream."""
    provider = provider_of(bundle)
    ours, theirs = socket.socketpair()
    got = []

    async def drain():
        pass
    guest = types.SimpleNamespace(writer=types.SimpleNamespace(write=got.append, drain=drain))
    up = asyncio.ensure_future(provider.Service.bytes_up(None, provider.Incoming(
        *await asyncio.open_connection(sock=theirs)), guest))
    await asyncio.sleep(.05)
    ours.sendall(b"more")
    ours.close()
    await asyncio.wait([up], timeout=5)
    return got


def hangup(bench):
    """The AP closes a stream. What it had carried must not have an effect."""
    c = Client(bench)
    for sent in ("a request", "half of one"):
        late = Client(bench)
        os.kill(bench.service.pid, signal.SIGSTOP)
        late.send(ACQUIRE, request(), b"small", b"worker", 60, 0)
        late.close()
        os.kill(bench.service.pid, signal.SIGCONT)
        check(f"{sent} of a client that is gone makes no worker", c.ask(LIST) == (OK, []), "")
    far = Client(bench)
    with contextlib.suppress(OSError):
        far.s.sendall(hosting.record(ACQUIRE, hosting.REQUESTS[ACQUIRE].pack(request(), b"none", b"worker", 60, 0)) + bytes(1 << 20))
    try:
        while ended := far.s.recv(65536):
            pass
    except ConnectionError:
        ended = b""
    except TimeoutError:
        ended = b"no end"
    check("a client that sends far ahead of its answers loses the stream", not ended, ended)
    check("nor do bytes for a peer port", asyncio.run(revoked(bench.args.bundle)) == [], "")
    c, a = bench.worker()
    agent = bench.give(a, "cell_stop.main")
    guest = bench.agent(a)
    for label in (b"one", b"two"):  # to stop, and to stay
        guest.guest(START, start(bench.program("cell_stop.main"), label))
    mine = {name: (i, n) for i, (n, name) in cells(agent).items()}
    agent.guest(4, struct.pack("<IIQ", mine["one"][0], 0, mine["one"][1]))
    target = mine["two"]

    def lives(i, n):  # the program may start a child meanwhile, so not the whole list
        return cells(agent).get(i, (0,))[0] == n
    until("a client that stays can stop a program", lambda: not lives(*mine["one"]))  # one that runs ends a bit later
    check("and that one alone", lives(*target), mine)
    late = bench.give(a)
    os.kill(bench.service.pid, signal.SIGSTOP)
    late.s.sendall(hosting.record(4, struct.pack("<IIQ", target[0], 0, target[1])))
    late.close()
    os.kill(bench.service.pid, signal.SIGCONT)
    time.sleep(.3)
    check("nor does one reach its guest", lives(*target), cells(agent))
    # The same while run.py holds it for the answer that another client waits for.
    late, vm = bench.give(a), boots.state(bench.run(a))["vm_pid"]
    os.kill(vm, signal.SIGSTOP)
    agent.s.sendall(hosting.record(5))
    time.sleep(.3)
    late.s.sendall(hosting.record(4, struct.pack("<IIQ", target[0], 0, target[1])) + hosting.record(5) * 40)
    time.sleep(.3)
    late.close()
    time.sleep(.3)
    os.kill(vm, signal.SIGCONT)
    while agent.read()[0] != 107:
        pass
    time.sleep(.5)
    check("also with more behind it", lives(*target), cells(agent))
    # More than the service holds, before the client reads an answer.
    late = bench.give(a)
    os.kill(vm, signal.SIGSTOP)
    piece = struct.pack("<QQ", size := (1 << 20) - 16, 0) + bytes(size)
    sender = threading.Thread(target=late.s.sendall, args=(hosting.record(10, piece) * 24,))
    sender.start()
    time.sleep(2)
    os.kill(vm, signal.SIGCONT)
    said = []
    while said.count(107) < 24:
        said.append(late.read()[0])
    sender.join()
    check("a client that sends 24 MiB at once waits and loses nothing", 108 not in said, said)


def lives(bench):
    """A guest starts itself again inside its VM, and cells get the old names."""
    if sys.platform != "darwin":
        print("     skipped: the garden CLI, which stages a root, is a Mac's")
        return
    link = ROOT / "_build" / f"{bench.home.parent.name}.sock"

    def garden(*words):
        done = subprocess.run([ROOT / "_build/garden", words[0], "-n", link.stem, *words[1:]], cwd=ROOT, text=True,
                              capture_output=True, timeout=90)
        return done.stdout + done.stderr

    # The next life finds the binary cache only if init has the same path.
    init, image = "/garden/_build/apps/init.bin", bench.home.parent / "lives.cpio"
    files = (ROOT / "_build/firecracker/service.list").read_text().replace("/start ", f"{init} ")
    dirs = "".join(f"dir {d} 0755 0 0\n" for d in ("/garden", "/garden/_build", "/garden/_build/apps"))
    (bench.home.parent / "lives.list").write_text(dirs + files)
    subprocess.run(["_build/linux/gen_init_cpio", "-t", "0", bench.home.parent / "lives.list"], cwd=ROOT, check=True,
                   stdout=image.open("wb"))
    bench.config["systems"]["lives"] = dict(bench.config["systems"]["worker"], initramfs=str(image),
                                            line=f"gateway=0 first=1 -- /gateway {init}")
    bench.kill()
    bench.start()
    c, a = bench.worker(system=b"lives")
    link.symlink_to(bench.run(a) / "agent.sock")
    try:
        bench.agent(a).push((PROGRAMS / "sys.gateway.main.bin").read_bytes())
        said = garden("stage", "bedrock=_build/bedrock", "init=_build/apps/init.bin",
                      f"gateway={PROGRAMS.relative_to(ROOT) / 'sys.gateway.main.bin'}")
        root = said.split("root ")[1][:64]
        was, targets = [], []
        for life in (1, 2, 3):
            now = Client(bench).inspect(a)
            check(f"life {life} is the same allocation's", now.state == READY and now.ready == a.ready, now)
            agent = bench.give(now, "ping.main", "cell_stop.main")
            if life == 2:
                c.send(LAUNCH, a.id, now.boot, request(), start(bench.program("cell_stop.main")))
                while not (launch := Launch(c.read()[1])).incarnation:
                    pass
                targets.append((launch.cell, launch.incarnation))
            if life == 3:
                targets.append(bench.incarnation(a))
            for boot in was:
                check("an earlier boot is stale", Client(bench).ask(CONNECT, a.id, boot, AGENT, 0)[0] == E_STALE
                      and Client(bench).ask(LAUNCH, a.id, boot, request(), start(b"x"))[0] == E_STALE, "")
            if life < 3:
                was.append(now.boot)
                said = garden("activate", root)
                check("its streams end with it", agent.s.recv(1) == b"", said)
                until("the same VM has another boot", lambda: Client(bench).inspect(a).boot not in was)
        check("two boots have a cell of one slot and incarnation", targets[0] == targets[1], targets)
        end = c.answer()[1][-1]
        check("and the end of one is not taken for the other's", end.state == UNKNOWN and end.boot == was[1], end)
        print(f"      {len(list(bench.run(a).glob('*.sock')))} sockets")
    finally:
        link.unlink()


def compiler(bench):
    """The compiler's own stream and driver, through the service."""
    c, a = bench.worker(size=b"build", system=b"compiler", seconds=300)
    check("it takes no launch", c.launch(a, request(), start(b"x")) == E_REFUSED, "")
    check("and has no agent stream", c.ask(CONNECT, a.id, a.boot, AGENT, 0)[0] == E_REFUSED, "")
    path = bench.home.parent / "peer"
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(str(path))
    listener.listen()

    def carry():
        near, _ = listener.accept()
        far = Client(bench)
        check("its peer stream opens", far.ask(CONNECT, a.id, a.boot, PEER, 0)[0] == OK, "")
        check("to one client", c.ask(CONNECT, a.id, a.boot, PEER, 0)[0] == 4, "")
        far.s.settimeout(None)

        def pump(source, sink):
            while data := source.recv(65536):
                sink.sendall(data)
            with contextlib.suppress(OSError):
                sink.shutdown(socket.SHUT_WR)
        back = threading.Thread(target=pump, args=(far.s, near))
        back.start()
        pump(near, far.s)
        back.join()

    threading.Thread(target=carry, daemon=True).start()
    out = bench.home.parent / "out"
    subprocess.run([sys.executable, ROOT / "tools/native-build.py", "--jobs", "1", "--tree", ROOT / "src", "--inputs",
                    ROOT / "_build/native", "--connect", path, "--out", out, "tests.hello.main"], check=True)
    check("it builds what a local compiler does",
          (out / "tests.hello.main.bin").read_bytes() == bench.program("hello.main"), "")
    until("and is over when its batch is", lambda: c.inspect(a).state == ENDED)
    check("by itself", c.inspect(a).reason == GUEST, c.inspect(a))
    idle(bench)


IDLE_SECONDS = 3  # a named instance's in these tests


def keep(bench, **changes):
    """One named instance of Alice's, whose store is not under the service's home."""
    store = bench.home.parent / "mine.store"
    if not store.exists():
        with store.open("xb") as f:
            f.truncate(256 << 20)
    instance = dict({"account": ALICE.hex(), "size": "small", "store": str(store), "management": ["/gateway", "/start"],
                     "idle": IDLE_SECONDS}, **changes)
    bench.config["systems"]["mine"] = dict(bench.config["systems"]["worker"], instance=instance)
    bench.kill()
    bench.start()
    return store


def wake(bench, one=None, seconds=120, size=b"small"):
    c = Client(bench)
    result, a = c.acquire(one or request(), size=size, system=b"mine", seconds=seconds)
    check("the instance is up", result == OK and a.state == READY, (result, a))
    return c, a


def count(bench, a, want):
    """Run a program that counts its runs in the instance's store."""
    end = Client(bench).launch(a, request(), start(bench.program("counter.main"), b"counter"))
    check(f"its store says {want}", end.state == COMPLETED and printed(end) == f"counter: {want}\n", end)
    return end


def stopped(bench, a):
    until("it stops by itself", lambda: Client(bench).inspect(a).state == ENDED, IDLE_SECONDS + 15)
    end = Client(bench).inspect(a)
    check("because it had no work", end.reason == IDLE and not bench.alive(a), end)
    log = (bench.run(a) / "console.log").read_text(errors="replace")
    check("and in order", "bedrock: halt" in log, log)
    return end


def named(bench):
    """An instance keeps its store and its programs while it uses no machine."""
    keep(bench)
    c, a = wake(bench, one := request())
    check("and says that it stops by itself", a.flags == STOPS_IDLE, a)
    agent = bench.give(a, "counter.main")
    count(bench, a, 1)
    last = count(bench, a, 2)
    agent.guest(5)
    end = stopped(bench, a)
    waited = (end.ended - last.ended) / 1000
    check(f"{waited:.1f} s after its last work, with a client connected", IDLE_SECONDS <= waited < IDLE_SECONDS + 3, "")
    check("its use ends there", end.vcpu_ms == end.ended - end.ready, end)
    for _ in range(5):
        now = c.inspect(a)
        c.ask(LIST)
        check("to look at it neither wakes nor charges it", vars(now) == vars(end) and not bench.alive(a), now)
    check("the request that woke it gives that end, not another start", c.acquire(one, system=b"mine")[1].state == ENDED
          and not bench.alive(a), "")
    old = a
    c, a = wake(bench)
    check("a wake is an allocation and a boot of its own", a.id != old.id and a.boot != old.boot, a)
    again = count(bench, a, 3)  # nobody pushed it this time
    check("its cell has the slot and incarnation of the last boot's",
          (again.cell, again.incarnation) == (last.cell, last.incarnation - 1), (last, again))
    job = start(b"x")
    check("the last boot's handles are over", c.ask(CONNECT, old.id, old.boot, AGENT, 0)[0] == E_ENDED
          and c.launch(old, request(), job) == E_ENDED, "")
    check("also with the new allocation", c.ask(CONNECT, a.id, old.boot, AGENT, 0)[0] == E_STALE
          and c.ask(LAUNCH, a.id, old.boot, request(), job)[0] == E_STALE, "")
    os.kill(boots.state(bench.run(a))["runner_pid"], signal.SIGKILL)
    until("its machine is lost", lambda: c.inspect(a).state == ENDED)
    c, a = wake(bench)
    count(bench, a, 4)
    c.release(a)
    idle(bench)


def warm(bench):
    """What keeps an instance up: any program in it that lives, and nothing else."""
    keep(bench)
    c, a = wake(bench)
    bench.give(a, "cell_stop.main", "ping.main").close()
    c.send(LAUNCH, a.id, a.boot, request(), start(bench.program("cell_stop.main")))
    while Launch(c.read()[1]).state != PENDING:
        pass
    c.close()
    time.sleep(IDLE_SECONDS + 2)
    check("a program that sleeps and has no client keeps it up", Client(bench).inspect(a).state == READY, "")
    guest = bench.agent(a)
    finish(guest)
    began = time.time()
    stopped(bench, a)
    check("until some time after its end", IDLE_SECONDS - .1 <= time.time() - began < IDLE_SECONDS + 5, "")

    c, a = wake(bench)
    guest = bench.agent(a)
    guest.guest(START, start(bench.program("cell_stop.main")))  # the service knows nothing of it
    time.sleep(IDLE_SECONDS + 2)
    check("so does one that nobody launched here", c.inspect(a).state == READY, "")
    bench.kill()
    bench.start()
    time.sleep(IDLE_SECONDS + 2)
    check("also for a service that starts again", Client(bench).inspect(a).state == READY, "")
    child, incarnation = max((i, n) for i, (n, name) in cells(guest).items() if name[0] != "/")
    guest.guest(30, struct.pack("<IIQ", child, 0, incarnation))  # AGENT_PAUSE
    time.sleep(IDLE_SECONDS + 1)
    check("and one that is paused", Client(bench).inspect(a).state == READY, "")
    finish(guest)
    stopped(bench, a)

    # The watch is lost while the program runs, after the guest named its cell
    # and before the service has that in its ledger.
    for named_ in (True, False):
        c, a = wake(bench)
        if not named_:
            bench.kill()
            bench.start(dies=("started", "before"))
            c = Client(bench)
        ask = request()
        c.send(LAUNCH, a.id, a.boot, ask, start(bench.program("cell_stop.main")))
        with contextlib.suppress(EOFError):
            while not Launch(c.read()[1]).incarnation:
                pass
        bench.kill()
        bench.start()
        time.sleep(IDLE_SECONDS + 2)
        check("a program whose watch was lost keeps it up", Client(bench).inspect(a).state == READY, "")
        guest = bench.agent(a)
        finish(guest)
        end = Client(bench).outcome(a, ask)
        check("and its end is " + ("read from the guest" if named_ else "unknown"),
              (end.state, end.evidence) == ((COMPLETED, INSPECTED) if named_ else (UNKNOWN, 0)), end)
        stopped(bench, a)

    keep(bench, management=["/gateway"])
    c, a = wake(bench)
    time.sleep(IDLE_SECONDS + 2)
    check("one that runs more than was said stays up", (c.inspect(a).state, a.flags) == (READY, 0), a)
    c.release(a)
    c, a = wake(bench, seconds=45 if bench.args.kvm else 6)
    until("to its deadline", lambda: c.inspect(a).state == ENDED, 60)
    check("which holds for it too", c.inspect(a).reason == EXPIRED, "")


async def nonsense(bundle, *answers):
    """How a launch ends in a guest that this plays, which says what no guest should."""
    provider, answers, ends, kept = provider_of(bundle), list(answers), [], []

    class Guest(provider.Guest):
        @classmethod
        async def open(cls, run, life):
            return cls()

        def send(self, kind, payload=b""):
            pass

        async def read(self):
            if not answers:
                raise EOFError
            return answers.pop(0)

        def close(self):
            pass

    def settle(launch, state, evidence=0, code=0, flags=0, output=None):
        sqlite3.connect(":memory:").execute("SELECT ?", (flags,))  # which takes 63 bits
        ends.append(state)
    provider.Guest = Guest
    ledger = types.SimpleNamespace(dispatch=lambda _: True, started=lambda _, target: kept.append(target), settle=settle)
    service = types.SimpleNamespace(ledger=ledger, notify=lambda: None, run=lambda _: Path("/none"))
    service.look = lambda *launch: provider.Service.look(service, *launch)
    await provider.Service.watch(service, dict(allocation=b"a", boot=b"b", target=None, state=WAITING, start=start(b"x")))
    return ends, all(len(target) == 16 for target in kept)


def many(bench):
    """Many launches at once in one instance, by several clients."""
    target = struct.pack("<IIQ", 1, 0, 1)
    for what, said in ("a target of 3 bytes", [(STARTED, b"abc")]), ("flags of 64 bits", [
            (STARTED, target), (129, target + struct.pack("<qQ", 0, 1 << 63))]):  # AGENT_COMPLETED
        ends = asyncio.run(nonsense(bench.args.bundle, *said))
        check(f"a guest that answers {what} leaves its launch unknown", ends == ([UNKNOWN], True), ends)
    keep(bench, size="build")  # each label has memory of its own
    c, a = wake(bench, size=b"build")
    bench.give(a, "ping.main", "cell_stop.main").close()

    def client(label):
        mine, job = Client(bench), start(bench.program("ping.main"), label)
        return [mine.launch(a, request(), job) for _ in range(20)]
    alone = client(b"a")
    check("20 in a row complete with their output", all(e.state == COMPLETED and "ping: ok" in printed(e)
                                                        for e in alone), alone)
    ends = sum(together(*[lambda label=label: client(label) for label in (b"a", b"b", b"c")]), [])
    check("each of 60 by three clients completes", all(e.state == COMPLETED and e.code == 0 for e in ends),
          [vars(e) if isinstance(e, Launch) else e for e in ends if not isinstance(e, Launch) or e.state != COMPLETED or e.code])
    # Also where another cell got the slot before the output was read.
    check("and has its own output", all(e.output and "ping: ok" in printed(e) for e in ends),
          [printed(e) if e.output else None for e in ends])

    held = []
    for i in range(17):
        held.append(Client(bench))
        held[-1].send(LAUNCH, a.id, a.boot, request(), start(bench.program("cell_stop.main"), b"%d" % i))
        if i < 16:
            while not (launch := Launch(held[-1].read()[1])).incarnation:
                if launch.state == REFUSED:
                    check(f"program {i + 1} starts", False, vars(launch))
            held[-1].close()
    check("the 17th at once is refused before it is sent", held[-1].answer() == (E_LIMIT, []), "")
    check("and the 16 are known", [e.state for e in c.ask(INSPECT, a.id)[1][1:]].count(PENDING) == 16, "")
    c.release(a)

    # An upload longer than the idle time, in pieces.
    c, a = wake(bench, size=b"build")
    agent, piece, total = bench.give(a), 4096, 4096 * 14
    began = time.time()
    for at in range(0, total, piece):
        said = agent.guest(10, struct.pack("<QQ", total, at) + bytes(piece))
        if said[-1][0] != 107:
            check("a piece is taken", False, said)
        time.sleep(.5)
    check(f"an upload of {time.time() - began:.0f} s is not cut off", c.inspect(a).state == READY, "")
    stopped(bench, a)
    idle(bench)


def wakes(bench):
    """Who may wake it, when and how often at once."""
    store = keep(bench)
    ones = [request() for _ in range(5)]
    got = together(*[lambda one=one: Client(bench).acquire(one, system=b"mine") for one in ones])
    check("five wakes at once are one", len({a.id for _, a in got}) == 1 and all(r == OK for r, _ in got), got)
    a = got[0][1]
    c = Client(bench)
    check("which holds its size once", len([b for b in c.ask(LIST)[1] if b.state == READY]) == 1, "")
    check("another account cannot", Client(bench, BOB).acquire(request(), system=b"mine")[0] == E_REFUSED, "")
    check("nor its own at another size", c.acquire(request(), size=b"build", system=b"mine")[0] == E_REFUSED, "")
    bench.give(a, "counter.main").close()
    count(bench, a, 1)
    c.send(RELEASE, a.id)
    c.read()  # it is stopping
    got = together(*[lambda: Client(bench).acquire(request(), system=b"mine") for _ in range(3)])
    b = got[0][1]
    check("wakes while it stops wait for that and are one boot after it", {(r, w.id) for r, w in got} == {(OK, b.id)}
          and b.id != a.id and b.state == READY, got)
    check("which had the store after the last had left it", b.created >= Client(bench).inspect(a).ended, b)
    count(bench, b, 2)
    check("each of the first five has the first, over by now",
          {Client(bench).acquire(one, system=b"mine")[1].id for one in ones} == {a.id}, "")
    Client(bench).release(b)

    with store.open("rb") as other:
        fcntl.flock(other, fcntl.LOCK_EX)
        result, a = Client(bench).acquire(request(), system=b"mine")
        check("a store in use elsewhere fails the wake", (a.reason, a.vcpu_ms) == (FAILED, 0), a)
        until("and gives the capacity back", lambda: Client(bench).inspect(a).state == ENDED)
    c, a = wake(bench)
    count(bench, a, 3)
    mine = bench.config["systems"].pop("mine")
    bench.kill()
    bench.start()
    stopped(bench, a)  # also when nobody can wake it any more
    check("a name that is gone wakes nothing", Client(bench).acquire(request(), system=b"mine")[0] == E_REFUSED, "")
    bench.config["systems"]["mine"] = mine
    bench.kill()
    bench.start()
    c, a = wake(bench)
    late = Client(bench)
    c.send(RELEASE, a.id)
    c.read()
    late.send(ACQUIRE, request(), b"small", b"mine", 60, 0)
    late.close()
    check("a client that left while it waited wakes nothing", c.answer()[0] == OK, "")
    time.sleep(1)
    idle(bench)
    config = bench.home.parent / "bad"
    bad = json.loads(json.dumps(bench.config))
    bad["systems"]["mine"]["instance"]["store"] = str(bench.home / "x")
    config.write_text(json.dumps(bad))
    bench.kill()
    done = subprocess.run([sys.executable, bench.args.bundle / "service.py", bench.home, config, bench.path],
                          capture_output=True, text=True, timeout=20)
    check("a store among the workers' is refused", done.returncode == 1 and "its store" in done.stderr, done)
    for key in ("management", "idle", "account", "size"):
        bad = json.loads(json.dumps(bench.config))
        del bad["systems"]["mine"]["instance"][key]
        config.write_text(json.dumps(bad))
        done = subprocess.run([sys.executable, bench.args.bundle / "service.py", bench.home, config, bench.path],
                              capture_output=True, text=True, timeout=20)
        check(f"so is one without {key}", done.returncode == 1 and key in done.stderr, done)
    for key, value in ("management", ["/gateway", 1]), ("store", "relative"), ("idle", 0):
        bad = json.loads(json.dumps(bench.config))
        bad["systems"]["mine"]["instance"][key] = value
        config.write_text(json.dumps(bad))
        done = subprocess.run([sys.executable, bench.args.bundle / "service.py", bench.home, config, bench.path],
                              capture_output=True, text=True, timeout=20)
        check(f"and one with {key} {value}", done.returncode == 1 and key in done.stderr, done)
    # The name goes to another account while it is up.
    bench.start()
    c, a = wake(bench)
    bench.config["systems"]["mine"]["instance"]["account"] = BOB.hex()
    bench.kill()
    bench.start()
    result, b = Client(bench, BOB).acquire(request(), system=b"mine")
    check("a new owner does not get the last one's allocation", b.id != a.id and b.reason == FAILED, (result, b))
    Client(bench).release(a)
    bench.kill()
    bench.start()


def joins(bench):
    """A wake counts for the day. A request that joins an instance that is up does not."""
    bench.config["accounts"][ALICE.hex()]["daily"] = 2
    keep(bench)
    c, a = wake(bench)
    got = [c.acquire(request(), system=b"mine") for _ in range(3)]
    check("three more requests get the one that is up", {(r, b.id) for r, b in got} == {(OK, a.id)}, got)
    c.release(a)
    c, b = wake(bench, one := request())
    check("and the next wake is the last of the day", b.id != a.id, b)
    check("which others can still join", c.acquire(request(), system=b"mine")[1].id == b.id, "")
    with contextlib.closing(sqlite3.connect(bench.home / "ledger", timeout=10)) as db, db:
        db.executemany("INSERT INTO requests VALUES (?, ?, 'small', 'mine', 120, ?)",
                       [(ALICE, request(), b.id) for _ in range(1021)])
    got = together(*[lambda: Client(bench).acquire(request(), system=b"mine") for _ in range(4)])
    check("up to 1,024", sorted(r for r, _ in got) == [OK, E_LIMIT, E_LIMIT, E_LIMIT], got)
    check("one of them can ask again", c.acquire(one, system=b"mine")[1].id == b.id, "")
    check("and the list names it", b.id in [d.id for d in c.ask(LIST)[1]], "")
    c.release(b)
    check("one that stopped does not wake again that day", c.acquire(request(), system=b"mine") == (E_LIMIT, None), "")
    bench.age(a, 24 * 3600_000)
    wake(bench)


def edge(bench):
    """Starts that arrive just as the instance stops. Each runs once or is refused."""
    keep(bench, idle=.6)
    done = refused = 0
    c, a = wake(bench)
    # The guest takes a while to say that it is empty, and a start comes meanwhile.
    bench.give(a, "counter.main").close()
    vm = boots.state(bench.run(a))["vm_pid"]
    os.kill(vm, signal.SIGSTOP)
    time.sleep(7)
    check("a guest that does not answer is not empty", c.inspect(a).state == READY, "")
    os.kill(vm, signal.SIGCONT)  # it answers, and the time without work begins
    time.sleep(.3)
    os.kill(vm, signal.SIGSTOP)
    time.sleep(1.5)
    c.send(LAUNCH, a.id, a.boot, request(), start(bench.program("ping.main")))
    c.s.settimeout(1)
    check("a start is taken while it is asked", Launch(c.read()[1]).state in (WAITING, PENDING), "")
    c.s.settimeout(90)
    os.kill(vm, signal.SIGCONT)
    check("and has an answer of the guest's", c.answer()[1][-1].state == REFUSED
          and c.inspect(a).state == READY, "")
    total, pause = 0, .6
    a = Client(bench).acquire(request(), system=b"mine")[1]
    for _ in range(60):
        if done >= 5 and refused >= 5:
            break
        end = Client(bench).launch(a, request(), start(bench.program("counter.main"), b"counter"))
        if isinstance(end, Launch):
            total += 1
            if end.state != COMPLETED or printed(end) != f"counter: {total}\n":
                check("a start that was taken ran", False, (total, end))
            done += 1
            pause += .05
        elif end == E_ENDED:
            refused += 1
            pause -= .05
            a = Client(bench).acquire(request(), system=b"mine")[1]
        else:
            check("a start is taken or refused", False, end)
        time.sleep(pause)  # which finds the moment of the stop, wherever this machine has it
    check(f"{done} starts ran, {refused} came too late and none is unknown", done >= 5 and refused >= 5, "")
    count(bench, a if Client(bench).inspect(a).state == READY else Client(bench).acquire(request(), system=b"mine")[1],
          total + 1)


def worked(bench):
    """hosting.json, one exchange for the tests of other clients."""
    del bench
    r, a, b = b"\x01" * 16, b"\xa0" * 16, b"\xb0" * 16
    at = 1798700000000

    def allocation(boot, state, reason, ready, ended, *used):
        return record(ALLOCATION, hosting.ALLOCATION_RECORD.pack(
            a, boot, r, b"small", b"worker", state, reason, 1, 0, SMALL, at, ready, at + 600000, ended, *used))

    def launched(state, evidence, cell, incarnation, ended):
        return record(LAUNCHED, hosting.LAUNCHED_RECORD.pack(
            a, b, b"\x02" * 16, state, evidence, cell, 0, incarnation, 0, 0, at + 2000, ended))

    def done(kind):
        return record(DONE, hosting.DONE_RECORD.pack(kind, OK))

    def ask(kind, *fields):
        return record(kind, hosting.REQUESTS[kind].pack(*fields))

    example = [
        ("ACQUIRE", ask(ACQUIRE, r, b"small", b"worker", 600, 0)),
        ("ALLOCATION booting", allocation(bytes(16), BOOTING, 0, 0, 0, 0, 0)),
        ("ALLOCATION ready", allocation(b, READY, 0, at + 1000, 0, 0, 0)),
        ("DONE", done(ACQUIRE)),
        ("CONNECT agent", ask(CONNECT, a, b, AGENT, 0)),
        ("DONE", done(CONNECT)),
        ("LAUNCH", ask(LAUNCH, a, b, b"\x02" * 16, b"\xc0" * 32 + struct.pack("<II", 0, 0) + b"job".ljust(232, b"\0"))),
        ("LAUNCHED waiting", launched(WAITING, 0, 0, 0, 0)),
        ("LAUNCHED pending", launched(PENDING, 0, 3, 7, 0)),
        ("LAUNCHED completed", launched(COMPLETED, WATCHED, 3, 7, at + 3000)),
        ("OUTPUT", record(OUTPUT, struct.pack("<QqQI256sI", 1, 0, (at + 2900) * 10**6, 3, b"ok\n", 0))),
        ("DONE", done(LAUNCH)),
        ("RELEASE", ask(RELEASE, a)),
        ("ALLOCATION stopping", allocation(b, STOPPING, RELEASED, at + 1000, at + 4000, 3000, SMALL * 3)),
        ("ALLOCATION ended", allocation(b, ENDED, RELEASED, at + 1000, at + 4000, 3000, SMALL * 3)),
        ("DONE", done(RELEASE))]
    said = json.loads(Path(__file__).with_name("hosting.json").read_text())
    check("the worked example is what the records say", said == [[n, d.hex()] for n, d in example],
          json.dumps([[n, d.hex()] for n, d in example], indent=0))


def serve(bench):
    """For another client: the AP's, or Garden's through it."""
    print(f"      the service's socket is {bench.path}\n      accounts {ALICE.hex()} and {BOB.hex()}\n"
          f"      sizes and systems in {bench.home.parent / 'config'}\n      ^C ends it and its workers", flush=True)
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    with contextlib.suppress(KeyboardInterrupt):
        bench.service.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--vmm")
    parser.add_argument("--kvm", action="store_true")
    parser.add_argument("--bundle", type=Path, default=ROOT / "_build/firecracker/bundle")
    parser.add_argument("--serve", action="store_true")
    parser.add_argument("case", nargs="*")
    args = parser.parse_args()
    args.vmm = args.vmm or build_standin()
    cases = {f.__name__: f for f in (worked, use, crowd, daily, accounts, failed, expiry, stuck, runner, ended, late, replies, hangup,
                                     lives, compiler, named, warm, wakes, joins, edge, many)}
    for names in ("acquire", "ready"), ("launch", "dispatch"), ("started", "settle"), ("close", "freed"):
        cases["crash-" + names[0]] = lambda bench, names=names: crashes(bench, *names)
    if args.serve:
        cases, args.case = {"serve": serve}, []
    for name in args.case or cases:
        print(name, flush=True)
        with tempfile.TemporaryDirectory(dir="/tmp", prefix="h-") as tmp:
            bench = Bench(Path(tmp).resolve(), args)
            try:
                cases[name](bench)
            except BaseException:
                for path in (*bench.home.glob("*/said"), *bench.home.glob("*/r/console.log")):
                    print(path.read_text(errors="replace")[-2000:])
                raise
            finally:
                bench.clean()


if __name__ == "__main__":
    main()
