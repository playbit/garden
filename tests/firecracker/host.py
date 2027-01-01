#!/usr/bin/env python3
"""Manage an instance through the parent's `garden host`, as a Mac does over ssh.

python3 tests/firecracker/host.py [--vmm PROGRAM] [--kvm]

Needs no other machine: ssh would run the same command. Several clients share
the one agent stream, a watched start's end goes to who asked, and nothing
but the store passes from one boot to the next.
"""
import argparse
import asyncio
import hashlib
import json
import os
from pathlib import Path
import shlex
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time

from test import ROOT, SCRIPTED, STORE, build_standin, check, wait_for

BUNDLE = ROOT / "_build/firecracker/bundle"
OPENED = struct.pack("<III", 200, 4, 0)


class Client:
    """`garden host connect`, whose input and output are the agent stream."""

    def __init__(self, bench, name="dev"):
        ours, theirs = socket.socketpair()
        self.p = subprocess.Popen([bench.garden, "host", "connect", name], env=bench.env, stdin=theirs, stdout=theirs,
                                  stderr=subprocess.PIPE)
        theirs.close()
        ours.settimeout(40)
        self.s, self.f = ours, ours.makefile("rb")
        self.opened = self.f.read(12)

    def send(self, kind, payload=b""):
        self.s.sendall(struct.pack("<II", kind, len(payload)) + payload)

    def read(self):
        header = self.f.read(8)
        if len(header) < 8:
            return None, b""
        kind, size = struct.unpack("<II", header)
        return kind, self.f.read(size)

    def answer(self, *ends):
        """The records up to the one that ends an answer."""
        got = []
        while not got or got[-1][0] not in ends:
            got.append(self.read())
            if got[-1][0] is None:
                break
        return [r for r in got if r[0] != 200]

    def close(self):
        self.f.close()
        self.s.close()
        self.p.wait(10)
        self.p.stderr.close()


class Bench:
    def __init__(self, tmp, args):
        self.tmp, self.garden = tmp, BUNDLE / "garden"
        self.env = dict(os.environ, GARDEN_INSTANCES=str(tmp), GARDEN_RUN=shlex.join(
            ["--firecracker", str(args.vmm)] + (["--kvm"] if args.kvm else [])))
        for name in ("dev", "other"):
            (tmp / name).mkdir()
            with (tmp / name / "store").open("xb") as f:
                f.truncate(STORE)
            (tmp / name / "instance.json").write_text(json.dumps(
                {"memory": 256, "cpus": 1, "initramfs": "service.cpio", "line": "gateway=0 first=1 -- /gateway /start"}))

    def host(self, *words, only=None):
        env, words = self.env, ["host", *words]
        if only:
            env, words = dict(env, SSH_ORIGINAL_COMMAND=" ".join(["garden", *words])), ["host", "only", only]
        done = subprocess.run([self.garden, *words], env=env, text=True, capture_output=True, timeout=100)
        return done.returncode, done.stdout, done.stderr


def source(kind, flags=0, where=b"main", name=b""):
    # struct source_request: kind, flags, text, columns, base, session, where, name, other
    return struct.pack("<IIII32s72s72s592s592s", kind, flags, 0, 0, b"", b"", where, name, b"")


def refused(said):
    kind, data = said[-1]
    return kind == 108 or kind == 107 and struct.unpack("<IIq", data)[2] < 0


def start(digest, watch):
    # struct agent_start: hash, flags, ram_mib, name, reserved to 272 bytes
    return digest + struct.pack("<II", 64 if watch else 0, 0) + b"hello".ljust(232, b"\0")


async def turns():
    """The port against a guest that this plays, which sees what a gateway
    would not tell: the order of the records and what else reaches it."""
    sys.path.insert(0, str(ROOT / "host/firecracker"))
    from agentport import AgentPort, record

    async def pair(serve):
        ours, theirs = socket.socketpair()
        reader, writer = await asyncio.open_connection(sock=theirs)
        task = asyncio.ensure_future(serve(reader, writer))
        return (*await asyncio.open_connection(sock=ours), task)

    async def read(reader, seconds=2):
        try:
            head = await asyncio.wait_for(reader.readexactly(8), seconds)
        except asyncio.TimeoutError:
            return None
        kind, size = struct.unpack("<II", head)
        return kind, await reader.readexactly(size)

    def done(kind, result):
        return record(107, struct.pack("<IIq", kind, 0, result))

    port = AgentPort(lambda: None)
    guest, to_guest, _ = await pair(port.from_guest)
    (a, to_a, _), (b, to_b, b_task) = await pair(port.from_client), await pair(port.from_client)

    to_a.write(record(5))
    check("a request reaches the guest", await read(guest) == (5, b""), "")
    to_b.write(record(14))
    check("another's waits for the end of its answer", await read(guest, .3) is None, "")
    to_guest.write(record(102, b"a's") + done(5, 1))
    check("which goes to who asked", [await read(a), await read(a)] == [(102, b"a's"), (107, done(5, 1)[8:])], "")
    check("and then comes its turn", await read(guest) == (14, b""), "")
    to_guest.write(done(14, 0))
    check("with its own answer", await read(b) == (107, done(14, 0)[8:]), "")

    target = struct.pack("<IIQ", 4, 0, 9)
    to_b.write(record(11, start(bytes(32), True)))
    await read(guest)
    to_guest.write(record(126, target) + done(11, 4))
    await read(b), await read(b)
    to_b.close()
    check("a client that leaves its wait is forgotten in the guest", await read(guest) == (39, target), "")
    to_guest.write(done(39, 0) + record(129, target + bytes(16)))
    check("and nobody else hears of it", await read(a, .3) is None, "")

    b, to_b, _ = await pair(port.from_client)
    to_a.write(record(17, bytes(32) + struct.pack("<I", 1)))
    await read(guest)
    to_guest.write(done(17, 0))
    await read(a)
    to_b.write(record(17) + record(5))
    check("a receipt from another client is refused", await read(b) == (107, done(17, -1)[8:]), "")
    check("and nothing comes between a commit and its receipt", await read(guest, .3) is None, "")
    to_a.write(record(17))
    check("which the guest gets from who activated", await read(guest) == (17, b""), "")
    kind, marker = await read(guest)
    to_guest.write(record(101, marker))
    check("and then the next request", kind == 1 and await read(guest) == (5, b""), "")
    to_guest.write(record(102, bytes(1 << 20)) * 8 + done(5, 1))
    to_guest.close()
    await asyncio.sleep(.5)
    check("the end of the guest waits for a slow client", not port.done.is_set(), "")
    got = [await read(b) for _ in range(9)]
    await asyncio.wait_for(port.done.wait(), 5)
    check("which gets its whole answer", got[-1] == (107, done(5, 1)[8:]), got[-1])
    to_a.close()
    to_b.close()


def cut(tmp, bundle):
    """A gateway that does nothing about a halt, and somebody in a hurry."""
    vmm = tmp / "stuck"
    vmm.write_text(SCRIPTED.replace("_7002", "_7001"))
    vmm.chmod(0o755)
    with (tmp / "stuck.store").open("xb") as f:
        f.truncate(STORE)
    runner = subprocess.Popen(
        [sys.executable, bundle / "run.py", "--dir", tmp / "stuck.run", "--store", tmp / "stuck.store", "--timeout", "0",
         "--firecracker", vmm, bundle / "Image", bundle / "hello.cpio", json.dumps(["bedrock: x\n", 60, 1, False])],
        stdout=subprocess.PIPE, text=True)
    wait_for(tmp / "stuck.run/state.json", "agent")
    runner.send_signal(signal.SIGTERM)
    time.sleep(.5)
    waited, began = runner.poll() is None, time.monotonic()
    runner.send_signal(signal.SIGUSR1)
    out, _ = runner.communicate(timeout=30)
    check("SIGUSR1 ends a halt that hangs", waited and "killed" in out and time.monotonic() - began < 5, out)


def drive(bench):
    code, _, err = bench.host("boot", "nobody")
    check("a missing instance is refused, nothing started", code == 2 and "no instance" in err, err)
    code, _, err = bench.host("boot", "dev", "binary.bin")
    check("a boot takes no binary of the host", code == 2, err)
    code, out, err = bench.host("boot", "dev")
    check("boot returns once the gateway answers", code == 0, out + err)
    code, _, err = bench.host("boot", "dev")
    check("a second boot of it is refused, nothing started", code == 2 and "running already" in err, err)
    code, out, _ = bench.host("instances")
    check("instances lists the running and the stopped", "dev: running" in out and "other: stopped" in out, out)
    code, _, err = bench.host("halt", "dev", only="other")
    check("a key for another name is refused", code == 1 and "may not manage" in err, err)
    code, out, err = bench.host("instances", only="dev")
    check("a key sees its own instance and no other", code == 0 and "dev: running" in out and "other" not in out, out + err)
    code, out, err = bench.host("console", "dev", "1", only="dev")
    check("and may manage it", code == 0 and out, err)
    code, _, err = bench.host("boot", "other", "incognito=1")
    check("a word that cannot be honoured is named", code == 2 and "incognito=1" in err, err)

    one, two = Client(bench), Client(bench)
    check("connect says that the socket is open", one.opened == two.opened == OPENED, one.opened)
    program = (ROOT / "_build/firecracker/programs/tests.hello.main.bin").read_bytes()
    digest = hashlib.sha256(program).digest()
    # struct agent_push: the whole size, this piece's offset
    one.send(10, struct.pack("<QQ", len(program), 0) + program)
    pushed = one.answer(107, 108)
    check("a client gives the instance a program", digest in pushed[0][1], pushed)
    one.send(11, start(digest, True))
    started = one.answer(107, 108)
    check("it starts by the hash of its bytes", started[0][0] == 126 and started[-1][0] == 107, started)
    began = time.monotonic()
    two.send(5)  # CELLS
    cells = two.answer(107, 108)
    check("a second client inspects while the first waits", len(cells) > 3 and {k for k, _ in cells} == {102, 107}, cells)
    print(f"     in {time.monotonic() - began:.3f} s")
    ended = one.answer(129)
    check("the watched end goes to the client that asked", ended[-1][0] == 129 and ended[-1][1][:16] == started[0][1], ended)
    check("with the program's own exit, 0", struct.unpack("<qQ", ended[-1][1][16:32]) == (0, 1), ended)
    two.send(5)
    check("and to nobody else", {k for k, _ in two.answer(107, 108)} == {102, 107}, "")
    # A pushed program runs by the hash of its own bytes. That says nothing of
    # a source, and nothing here may answer as if it did.
    two.send(5)
    before = [d for k, d in two.answer(107, 108) if k == 102]
    two.send(22, source(18))  # what `garden src log main` asks
    said = two.answer(107, 108)
    check("a source operation is refused, there is no Source", refused(said), said)
    two.send(11, bytes(32) + start(digest, False)[32:] + source(30, 0x800, name=b"tests.hello.main"))
    said = two.answer(107, 108)
    check("so is a start that asks for a trusted build", refused(said) and 126 not in {k for k, _ in said}, said)
    two.send(5)
    after = [d for k, d in two.answer(107, 108) if k == 102]
    check("and neither made a cell", len(after) == len(before) > 0, (before, after))
    # Requests of two clients that are in flight at once, and receipts that
    # nobody is owed, which the guest would answer in somebody's turn.
    for _ in range(30):
        one.send(5)
        two.send(17)
        two.send(14)
        one.send(1, b"8 bytes!")
        mixed = [r[0] for r in one.answer(101)], two.answer(107, 108), two.answer(107, 108)
        if mixed[0].count(107) != 1 or mixed[1] != [(107, struct.pack("<IIq", 17, 0, -1))] \
                or mixed[2][-1][0] != 107 or any(k == 102 for k, _ in mixed[2]):
            check("each client gets its own answers", False, mixed)
    check("each client gets its own answers", True, "")
    two.send(11, start(digest, True))
    two.answer(107, 108)
    two.close()
    one.send(1, b"8 bytes!")
    check("the stream goes on when a client leaves its wait", one.answer(101)[-1] == (101, b"8 bytes!"), "")

    reader = subprocess.Popen(["tail", "-f", (bench.tmp / "dev/r1/config.json").resolve()], stdout=subprocess.DEVNULL)
    code, out, err = bench.host("halt", "dev")
    check("halt is in order with a client connected", code == 0 and "bedrock: halt" in out, out + err)
    code, out, _ = bench.host("instances")
    check("and takes no reader of its files for the VM", reader.poll() is None and "dev: stopped" in out, out)
    reader.kill()
    reader.wait()
    check("and the client hears the end", one.read()[0] is None, "")
    one.close()
    code, _, err = bench.host("connect", "dev")
    check("a stopped instance has no stream", code == 1 and "not running" in err, err)

    code, out, err = bench.host("boot", "dev")
    check("it boots again on the same store", code == 0, out + err)
    again = Client(bench)
    again.send(11, start(digest, True))
    check("the store kept the program", again.answer(107, 108)[0][0] == 126, "")
    check("and it ends again", again.answer(129)[-1][0] == 129, "")
    again.close()
    code, out, _ = bench.host("console", "dev", "3")
    check("console gives the last lines", code == 0 and len(out.splitlines()) == 3, out)
    code, out, err = bench.host("halt", "dev", "cut=1")
    check("cut=1 ends it at once", code == 0, out + err)

    code, out, err = bench.host("boot", "dev", "offscreen=1")
    runner = json.loads((bench.tmp / "dev/r3/state.json").read_text())["runner_pid"]
    check("a boot is no part of the login's session", code == 0 and os.getsid(runner) != os.getsid(0), out + err)
    os.kill(runner, signal.SIGKILL)
    time.sleep(.5)
    _, out, _ = bench.host("instances")
    code, _, err = bench.host("boot", "dev")
    check("a VM without its runner is seen and not booted twice", "dev: running, r3, without its runner" in out
          and code == 2 and "halt it first" in err, out + err)
    both = [subprocess.Popen([bench.garden, "host", "halt", "dev"], env=bench.env, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True) for _ in range(2)]
    said = [(p.communicate(timeout=40)[0], p.returncode) for p in both]
    # The one that comes after the end hears that.
    code = 0 if any(c == 0 for _, c in said) and all(c == 0 or "is not running" in t for t, c in said) else 1
    out, err = str(said), ""
    _, listed, _ = bench.host("instances")
    check("and halt ends it, also when two ask", code == 0 and "dev: stopped, r3" in listed, out + err + listed)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--vmm")
    parser.add_argument("--kvm", action="store_true")
    args = parser.parse_args()
    args.vmm = args.vmm or build_standin()
    asyncio.run(turns())
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gfh-") as tmp:
        cut(Path(tmp), BUNDLE)
        bench = Bench(Path(tmp), args)
        try:
            drive(bench)
        finally:
            bench.host("halt", "dev", "cut=1")


if __name__ == "__main__":
    main()
