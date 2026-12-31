#!/usr/bin/env python3
"""Home's keeper runs a test on real workers of the real hosting service.

tests/firecracker/service.py serves playbit.host/1 with local VMs. This file
stands where the access point stands: it names the account and carries the
bytes between the service's socket and the port of a guest that runs
src/tests/hosted_service.g. It drops one line right after a launch."""
import argparse
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
OPEN, DATA, CLOSE, PROGRAM, CUT = range(5)
LAUNCH = 5
ACCOUNTS = {1: bytes(range(0x10, 0x20)), 2: bytes(range(0x20, 0x30))}


def wait(what, seconds, ready):
    end = time.monotonic() + seconds
    while not (r := ready()):
        assert time.monotonic() < end, what
        time.sleep(.05)
    return r


def read(sock, n):
    data = b""
    while len(data) < n:
        more = sock.recv(n - len(data))
        if not more:
            raise EOFError
        data += more
    return data


class Bridge:
    def __init__(self, guest, service):
        self.guest, self.service, self.lock = guest, service, threading.Lock()
        self.lines, self.cut, self.launches, self.cuts = {}, False, 0, 0

    def say(self, kind, line, data=b""):
        with self.lock:
            self.guest.sendall(struct.pack("<III", kind, line, len(data)) + data)

    def back(self, line, sock):
        try:
            while data := sock.recv(4096):
                self.say(DATA, line, data)
            self.say(CLOSE, line)
        except OSError:
            pass  # The line was cut here, or the guest is done.

    def next(self):
        try:
            return struct.unpack("<III", read(self.guest, 12))
        except EOFError:
            return None

    def run(self):
        while head := self.next():
            kind, line, size = head
            data = read(self.guest, size)
            if kind == OPEN:
                sock = socket.socket(socket.AF_UNIX)
                sock.connect(self.service)
                sock.sendall(b"\x01" + ACCOUNTS[data[0]])
                assert read(sock, 1) == b"\x41"
                self.lines[line] = sock
                threading.Thread(target=self.back, args=(line, sock), daemon=True).start()
            elif kind == CUT:
                self.cut = True
            elif sock := self.lines.get(line):
                if kind == CLOSE:
                    self.lines.pop(line).close()
                    continue
                launch = len(data) == 328 and struct.unpack_from("<II", data) == (LAUNCH, 320)
                self.launches += launch
                sock.sendall(data)
                if launch and self.cut:
                    self.cut, self.cuts = False, self.cuts + 1
                    time.sleep(.05)
                    self.lines.pop(line).shutdown(socket.SHUT_RDWR)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--service", type=Path, default=ROOT / "tests/firecracker/service.py")
    args = parser.parse_args()
    kept = BUILD / "hosted-service-bin"
    kept.mkdir(exist_ok=True)
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", kept, "--inputs", BUILD / "native", "--tree", "src",
                    "tests.hosted_service.main=keeper.bin", "tests.hello.main=hello.bin"], cwd=ROOT, check=True)
    name = "k" + uuid.uuid4().hex[:4]
    console = BUILD / (name + ".console")
    host = subprocess.Popen([sys.executable, "-B", args.service, "--serve"], stdout=subprocess.PIPE, text=True)
    try:
        path = next(m[1] for line in host.stdout if (m := re.search(r"socket is (\S+)", line)))
        garden = lambda *a: subprocess.run([BUILD / "garden", *a[:1], "-n", name, *a[1:]], cwd=ROOT, check=True,
                                           capture_output=True, text=True, timeout=120)
        garden("boot", "offscreen=1", "incognito=1", "network=0", "service=0", "peer=0", "gateway=1",
               (kept / "keeper.bin").relative_to(ROOT), "_build/apps/gateway.g.bin")
        guest = socket.socket(socket.AF_UNIX)
        guest.connect(str(BUILD / (name + ".peer.sock")))
        bridge = Bridge(guest, path)
        threading.Thread(target=bridge.run, daemon=True).start()
        bridge.say(PROGRAM, 0, (kept / "hello.bin").read_bytes())
        log = lambda: console.read_text(errors="replace")
        try:
            wait("the keeper's end", 60, lambda: re.search(r"hosted_service: ok|: fault:|bedrock: halt", log()))
        except AssertionError:
            raise AssertionError("the keeper did not end:\n" + log()[-2500:]) from None
        print("\n".join(l for l in log().splitlines() if "hosted_service:" in l or "hello" in l and "bin" not in l))
        assert ": fault:" not in log(), log()[-3000:]
        assert (bridge.launches, bridge.cuts) == (2, 1), "each run is launched once"
        print("hosted-service: ok")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, capture_output=True)
        host.terminate()
        host.wait(60)


if __name__ == "__main__":
    main()
