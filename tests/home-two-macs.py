#!/usr/bin/env python3
"""The story of tests/home-link.py with Anna's Garden on one Mac and Ben's on
another, joined over a cable. Trusted cable only: nothing on it is encrypted
and neither end proves who it is.

This Mac tells the two what to do over ssh. What they do, and the timing,
runs on their own Mac, each in a built checkout.

    python3 tests/home-two-macs.py --root garden-two-macs --out /tmp/two \\
        anna@mac1.local=169.254.1.1 ben@mac2.local=169.254.2.2
"""
from importlib import import_module
import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import select
import shlex
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import traceback

from desktop.recovery import wait

link = import_module("home-link")
PORT = 53773


# ---- The cable: one process on each Mac, between the peer port and TCP


said = None


def reach(role, here, there):
    """One TCP connection between exactly these two addresses, or None for
    now. A pulled cable can take the address away until it is back."""
    sock = socket.socket()
    try:
        sock.settimeout(1)
        if role == "call":
            sock.bind((here, 0))
            sock.connect((there, PORT))
            return sock
        with sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind((here, PORT))
            sock.listen(1)
            far, peer = sock.accept()
        if peer[0] == there:
            return far
        far.close()
    except OSError as e:
        global said
        if str(e) != said and not isinstance(e, TimeoutError):
            said = str(e)
            print("cable:", role, said, flush=True)
        sock.close()
        time.sleep(.05)


def orphan():
    """End with whoever started this."""
    if os.getppid() == 1:
        sys.exit()


def carry(guest, far):
    """Copy both ways until either end closes. The bytes each way."""
    ends = {guest: far, far: guest}
    count = dict.fromkeys(ends, 0)
    try:
        while True:
            orphan()
            for source in select.select(list(ends), [], [], 1)[0]:
                data = source.recv(65536)
                if not data:
                    return count[guest], count[far]
                ends[source].sendall(data)
                count[source] += len(data)
    except OSError as e:
        print("cable:", e, flush=True)
        return count[guest], count[far]


def cable(role, here, there, port):
    """Join again whenever the connection or the Garden here goes away. Reach
    out only with the Garden here in hand, so the other end's bytes always
    have somewhere to go."""
    while True:
        orphan()
        with socket.socket(socket.AF_UNIX) as guest:
            try:
                guest.connect(port)
            except OSError:
                time.sleep(.05)
                continue
            far = None
            while far is None:
                orphan()
                far = reach(role, here, there)
            with far:
                far.settimeout(None)
                far.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                # Darwin netinet/tcp.h: idle seconds, then seconds between
                # probes, how many, and how long unanswered bytes may wait.
                far.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                for option, value in ((0x10, 2), (0x101, 1), (0x102, 3), (0x80, 5)):
                    far.setsockopt(socket.IPPROTO_TCP, option, value)
                print("cable: joined", far.getsockname(), far.getpeername(), flush=True)
                print("cable: parted, %d bytes out, %d in" % carry(guest, far), flush=True)


# ---- One Mac's Garden, which does what it is told on its standard input


class Here(link.Garden):
    wire = None

    def join(self, role, here, there):
        out = (link.BUILD / (self.name + ".cable")).open("a")
        self.wire = subprocess.Popen([sys.executable, "-u", __file__, "cable", role, here, there,
                                      link.BUILD / (self.name + ".peer.sock")], stdout=out, stderr=out)

    def part(self):
        if self.wire:
            self.wire.kill()
            self.wire.wait()
            self.wire = None

    def hold(self, still):
        """Nothing passes, and neither end is told."""
        self.wire.send_signal(signal.SIGSTOP if still else signal.SIGCONT)

    def joined(self, times):
        path = link.BUILD / (self.name + ".cable")
        wait(lambda: path.read_text().count("cable: joined") >= times, f"connection {times} over the cable")

    def cable_log(self):
        return (link.BUILD / (self.name + ".cable")).read_text()

    def edit_file(self, version):
        """Leave the version's app.g open in a Text Editor."""
        self.outline(version)
        self.click("app.g")
        self.click("Open")

    def digit(self, text):
        """Type over the last character so that the line has this text, save,
        and say when the save began."""
        self("input", "key 14 down", "key 14 up")
        self.keys(text[-1])
        self.see(text)
        time.sleep(.3)
        at = time.time()
        self("input", "key 125 down", "key 31 down", "key 31 up", "key 125 up")
        return at

    def watch(self, text):
        """Look for it from now on. It is not there yet."""
        assert text not in self("tree"), text + " is on screen already"

        def look():
            until = time.monotonic() + 30
            while time.monotonic() < until:
                begin = time.time()
                if text in self("tree"):
                    return time.time(), time.time() - begin
            raise RuntimeError("nothing arrived: " + text)

        self.eye = concurrent.futures.ThreadPoolExecutor(1)
        self.sight = self.eye.submit(look)

    def seen(self):
        """When it was first on screen here, and how long that look took."""
        self.eye.shutdown()
        return self.sight.result()

    def clock(self, role, here, there):
        """How far the other Mac's clock is ahead of this one's: the quickest
        of 200 questions, answered halfway."""
        until = time.monotonic() + 20
        sock = None
        while sock is None and time.monotonic() < until:
            sock = reach(role, here, there)
        with sock:
            sock.settimeout(5)
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            if role == "listen":
                while sock.recv(1):
                    sock.sendall(b"%20.6f" % time.time())
                return None
            best = []
            for _ in range(200):
                a = time.time()
                sock.sendall(b"?")
                text = b""
                while len(text) < 20:
                    text += sock.recv(20 - len(text))
                b = time.time()
                best.append((b - a, float(text) - (a + b) / 2))
            return min(best)


def serve(who, shots, package):
    """Answer one line of JSON with another until the other end goes away."""
    out = os.fdopen(os.dup(1), "w")
    os.dup2(2, 1)
    for end in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(end, lambda *_: sys.exit(1))
    for old in Path(shots).glob(f"*-{who}.png") if shots else ():
        old.unlink()
    with tempfile.TemporaryDirectory(prefix="garden-two-macs-") as directory:
        profile = Path(directory)
        garden = Here(profile, Path(shots) if shots else None, who)
        try:
            garden.install(Path(package) if package else None)
            print(json.dumps([True, garden.name]), file=out, flush=True)
            for line in sys.stdin:
                name, args = json.loads(line)
                args = [tuple(a) if isinstance(a, list) else a for a in args]
                try:
                    value = garden(*args) if name == "" else getattr(garden, name)(*args)
                    ok, value = True, value if isinstance(value, (str, int, float, list, tuple)) else None
                except Exception:
                    ok, value = False, traceback.format_exc()
                print(json.dumps([ok, value]), file=out, flush=True)
        finally:
            garden.part()
            garden("halt", ok=False)
            garden.link.unlink(missing_ok=True)


# ---- The two Macs as this one sees them


class Far:
    """A Garden on another Mac, with the methods of Here."""

    def __init__(self, place, who, args):
        self.host, _, self.address = place.partition("=")
        self.who = who
        shots = args.root + "/_build/two-macs" if args.out else ""
        self.shots = f"{self.host}:{shots}/" if shots else None
        command = (f"cd {shlex.quote(args.root)} && mkdir -p _build/two-macs && PATH=/opt/homebrew/bin:$PATH "
                   f"exec python3 -u tests/home-two-macs.py serve {who} "
                   f"{'_build/two-macs' if shots else shlex.quote('')} {shlex.quote(args.package)}")
        self.process = subprocess.Popen(["ssh", "-o", "BatchMode=yes", self.host, command], text=True,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def answer(self):
        line = self.process.stdout.readline()
        assert line, f"{self.who}'s Mac is gone"
        ok, value = json.loads(line)
        assert ok, f"{self.who}: {value}"
        return tuple(value) if isinstance(value, list) else value

    def ask_far(self, name, *args):
        self.process.stdin.write(json.dumps([name, args]) + "\n")
        self.process.stdin.flush()
        return self.answer()

    def __call__(self, *args):
        return self.ask_far("", *args)

    def __getattr__(self, name):
        if name.startswith("_"):
            raise AttributeError(name)
        return lambda *args: self.ask_far(name, *args)

    def leave(self):
        self.process.stdin.close()
        self.process.wait(60)


class Cable:
    """The link of tests/home-link.py, over TCP."""

    def __init__(self, a, b):
        self.a, self.b = a, b

    def join(self):
        self.b.join("listen", self.b.address, self.a.address)
        self.a.join("call", self.a.address, self.b.address)

    def part(self):
        self.a.part()
        self.b.part()


def pulled(anna, ben):
    """What a cable and a power cut do while the two are linked."""
    anna.outline("File Systems", "Weather")
    ben.outline("File Systems", "Weather")
    ben.hold(True)
    anna.branch("Main", "Held")
    anna.outline("Weather")
    ben.branch("Main", "Still")
    ben.outline("Weather")
    time.sleep(12)
    assert '"Held"' not in ben("tree") and '"Still"' not in anna("tree"), "the cable was not held"
    ben.hold(False)
    ben.see('"Held"', 60)
    anna.see('"Still"', 60)
    print("Nothing passed for 12 s, then each had the other's branch", flush=True)
    for cut, other, name in ((ben, anna, "Dim"), (anna, ben, "Bright")):
        joins = other.cable_log().count("cable: joined")
        cut.cut()
        other.outline("File Systems", "Weather")
        other.branch("Main", name)
        cut.boot()
        other.joined(joins + 1)
        cut.outline("File Systems", "Weather")
        cut.see(f'"{name}"', 60)
        print(f"{cut.who} lost power while linked, and has what {other.who} did since", flush=True)


def measure(anna, ben, version, text, count):
    """From a save on one Mac to its text in a window on the other."""
    anna.part()
    ben.part()
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        def ahead():
            listener = pool.submit(ben.clock, "listen", ben.address, anna.address)
            answer = anna.clock("call", anna.address, ben.address)
            listener.result()
            return answer

        clocks = [ahead()]
        Cable(anna, ben).join()
        for garden in (anna, ben):
            garden.outline("File Systems", "Weather")
            garden.edit_file(version)
        rows = {}
        for writer, reader, sign in ((anna, ben, 1), (ben, anna, -1)):
            # Put the caret after a letter at the end of the text.
            if writer is anna:
                writer.replace(f'fn greeting -> str = "{text}"', text.split()[-1], text.split()[-1] + " n")
            else:
                writer.replace(f'fn greeting -> str = "{text} {count % 10}"', str(count % 10), "n")
            took = []
            for i in range(1, count + 1):
                time.sleep(1)
                reader.watch(f"{text} {i % 10}")
                begin = writer.digit(f"{text} {i % 10}")
                at, look = reader.seen()
                took.append((begin, at, look, sign))
            rows[f"{writer.who} to {reader.who}"] = took
        anna.part()
        ben.part()
        clocks.append(ahead())
    print("Ben's clock is ahead by", ", ".join(f"{o * 1e3:.3f} ms (of {r * 1e3:.3f})" for r, o in clocks), flush=True)
    offset = statistics.mean(o for _, o in clocks)
    for way, took in rows.items():
        ms = [(at - begin - sign * offset) * 1e3 for begin, at, _, sign in took]
        looks = sorted(look * 1e3 for _, _, look, _ in took)
        print(way, "first", round(ms[0], 1), "then", describe(ms[1:]), "ms; a look takes",
              round(statistics.median(looks), 1), flush=True)
        print("  all:", *(round(v, 1) for v in ms), flush=True)


def describe(ms):
    s = sorted(ms)
    rank = lambda q: s[max(0, -(-len(s) * q // 100) - 1)]
    return f"p50 {rank(50):.1f}, p90 {rank(90):.1f}, max {s[-1]:.1f} of {len(s)}"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("anna", help="login@mac=its address on the cable")
    parser.add_argument("ben")
    parser.add_argument("--root", required=True, help="the built checkout on both Macs")
    parser.add_argument("--package", default="", help="a packaged Garden.app there, for its disk")
    parser.add_argument("--out", type=Path, help="keep screenshots here")
    parser.add_argument("--edits", type=int, default=20)
    parser.add_argument("--measure", action="store_true", help="only share a project, then time the edits")
    args = parser.parse_args()
    if args.edits < 2:
        parser.error("--edits: at least 2, since the first is told apart")
    anna, ben = gardens = [Far(place, who, args) for place, who in ((args.anna, "anna"), (args.ben, "ben"))]
    try:
        for garden in gardens:
            garden.name = garden.answer()
        wire = Cable(*gardens)
        if args.measure:
            link.meet(anna, ben, wire)
            measure(anna, ben, "Evening", "Good evening", args.edits)
        else:
            link.story(anna, ben, wire)
            pulled(anna, ben)
            measure(anna, ben, "Dawn", "Good day", args.edits)
        for garden in gardens:
            link.finish(garden)
    finally:
        for garden in gardens:
            garden.leave()
            if garden.shots:
                args.out.mkdir(parents=True, exist_ok=True)
                subprocess.run(["scp", "-q", garden.shots + f"*-{garden.who}.png", args.out])


if __name__ == "__main__":
    if sys.argv[1:2] == ["cable"]:
        cable(*sys.argv[2:])
    elif sys.argv[1:2] == ["serve"]:
        serve(*sys.argv[2:])
    else:
        main()
