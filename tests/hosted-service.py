#!/usr/bin/env python3
"""Home's keeper runs a test on real workers of the real hosting service.

tests/firecracker/service.py serves playbit.host/1 with local VMs. This file
stands where the access point stands: it names the account and carries the
bytes between the service's socket and the port of a guest that runs
src/tests/hosted_service.g. It drops one line right after a launch. A second
guest is the same person's other Home, and only looks."""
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
OPEN, DATA, CLOSE, PROGRAM, CUT, WATCH, SOURCE = range(7)
ACQUIRE, LIST, INSPECT, RELEASE, LAUNCH, OUTCOME, CONNECT = range(1, 8)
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


class Guest:
    """One Garden and what it asks the service for."""

    def __init__(self, service, kept):
        self.service, self.kept, self.lock = service, kept, threading.Lock()
        self.name = "k" + uuid.uuid4().hex[:4]
        self.lines, self.pushing, self.cut, self.asked = {}, set(), False, []

    def garden(self, verb, *args, check=True):
        subprocess.run([BUILD / "garden", verb, "-n", self.name, *args], cwd=ROOT, check=check, capture_output=True, timeout=120)

    def boot(self):
        self.garden("boot", "offscreen=1", "incognito=1", "network=0", "service=0", "peer=0", "gateway=1",
                    (self.kept / "keeper.bin").relative_to(ROOT), "_build/apps/gateway.g.bin")
        self.port = socket.socket(socket.AF_UNIX)
        self.port.connect(str(BUILD / (self.name + ".peer.sock")))
        threading.Thread(target=self.run, daemon=True).start()

    def log(self):
        return (BUILD / (self.name + ".console")).read_text(errors="replace").replace("\r", "")

    def ended(self):
        try:
            wait("", 60, lambda: re.search(r"hosted_service: ok|: fault:|bedrock: halt", self.log()))
        except AssertionError:
            raise AssertionError("no end:\n" + self.log()[-2500:]) from None
        assert "hosted_service: ok" in self.log(), self.log()[-2500:]
        print("\n".join(line for line in self.log().splitlines() if line.startswith("hosted_service:")), flush=True)

    def say(self, kind, line, data=b""):
        with self.lock:
            self.port.sendall(struct.pack("<III", kind, line, len(data)) + data)

    def back(self, line, sock):
        try:
            while data := sock.recv(4096):
                self.say(DATA, line, data)
            self.say(CLOSE, line)
        except OSError:
            pass  # The line was cut here, or the guest is done.

    def run(self):
        while True:
            try:
                kind, line, size = struct.unpack("<III", read(self.port, 12))
                data = read(self.port, size)
            except EOFError:
                return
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
                ask = 0
                if line not in self.pushing:  # Home sends each request whole.
                    ask, = struct.unpack_from("<I", data)
                    self.asked.append(ask)
                if ask == CONNECT:
                    self.pushing.add(line)
                sock.sendall(data)
                if ask == LAUNCH and self.cut:
                    self.cut = False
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
    host = subprocess.Popen([sys.executable, "-B", args.service, "--serve"], stdout=subprocess.PIPE, text=True)
    guests, done = [], False
    try:
        path = next(m[1] for line in host.stdout if (m := re.search(r"socket is (\S+)", line)))
        guests = first, second = Guest(path, kept), Guest(path, kept)
        for guest in guests:
            guest.boot()
        second.say(WATCH, 0)
        wait("the second Home looks", 20, lambda: LIST in second.asked)
        first.say(SOURCE, 0, (ROOT / "src/tests/hello.g").read_bytes())
        first.say(PROGRAM, 0, (kept / "hello.bin").read_bytes())
        for guest in guests:
            guest.ended()
        counts = [[guest.asked.count(kind) for kind in (ACQUIRE, CONNECT, LAUNCH, RELEASE)] for guest in guests]
        assert counts[0][:3] == [2, 2, 2] and not first.cut, counts
        assert counts[1] == [0, 0, 0, 0], counts
        done = True
        print("hosted-service: ok")
    finally:
        for guest in guests:
            guest.garden("halt", check=False)
            for left in BUILD.glob(guest.name + ".*") if done else ():
                left.unlink()
        host.terminate()
        host.wait(60)


if __name__ == "__main__":
    main()
