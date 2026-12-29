#!/usr/bin/env python3
"""Manage an instance through the parent's `garden host`, as a Mac does over ssh.

python3 tests/firecracker/host.py [--vmm PROGRAM] [--kvm]

Needs no other machine: ssh would run the same command. Several clients share
the one agent stream, a watched start's end goes to who asked, and nothing
but the store passes from one boot to the next.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import socket
import struct
import subprocess
import tempfile
import time

from test import ROOT, STORE, build_standin, check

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


def start(digest, watch):
    # struct agent_start: hash, flags, ram_mib, name, reserved to 272 bytes
    return digest + struct.pack("<II", 64 if watch else 0, 0) + b"hello".ljust(232, b"\0")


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
    two.send(11, start(digest, True))
    two.answer(107, 108)
    two.close()
    one.send(1, b"8 bytes!")
    check("the stream goes on when a client leaves its wait", one.answer(101)[-1] == (101, b"8 bytes!"), "")

    code, out, err = bench.host("halt", "dev")
    check("halt is in order with a client connected", code == 0 and "bedrock: halt" in out, out + err)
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


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--vmm")
    parser.add_argument("--kvm", action="store_true")
    args = parser.parse_args()
    args.vmm = args.vmm or build_standin()
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gfh-") as tmp:
        bench = Bench(Path(tmp), args)
        try:
            drive(bench)
        finally:
            bench.host("halt", "dev", "cut=1")


if __name__ == "__main__":
    main()
