#!/usr/bin/env python3
"""What a small program costs to read from one pinned revision of a project, a
path at a time and whole, as the project grows.

  python3 -B tests/pinned-scale.py --tree small|garden|art|large|full --out DIR

The guest is the filesystem program that holds a project in Home, on a store of
its own, and tests/fixtures/pinned/pinned_scale.g. The import, the pin and the
reads are timed apart. Each boot after the first starts with an empty guest."""
from importlib import import_module
from pathlib import Path
import argparse
import hashlib
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58, blob_id  # noqa: E402
BUILD = ROOT / "_build"
PACK, KEEP, ASK, CAPTURE, EDIT, HOLD, QUIT, PREPARE, FRAMED, LOSE, FIND = range(1, 12)
LOOK, READ, LIST = range(3)
VOLUME = "sys.home.drawings.volume.main"
PACK_BYTES, PACK_FILES = 12 << 20, 4000  # under std.fs.pack.LIMIT and BODIES
STATUS = "Ok Missing Invalid Conflict Full Stale Denied Damaged Offline Occupied Unavailable Busy End".split()


# ---- trees ----

def tracked():
    """Garden's own tracked files, each link as the text that it holds."""
    out = {}
    for row in subprocess.check_output(["git", "ls-files", "-sz"], cwd=ROOT).split(b"\0")[:-1]:
        mode, name = row.split(b" ")[0], row.split(b"\t", 1)[1].decode()
        out[name] = os.readlink(ROOT / name).encode() if mode == b"120000" else (ROOT / name).read_bytes()
    return out


def folder(path):
    return {str(p.relative_to(path)): os.readlink(p).encode() if p.is_symlink() else p.read_bytes()
            for p in sorted(path.rglob("*")) if p.is_symlink() or p.is_file()}


def generated(folders, files, size):
    """Ordinary G that no small program reaches, a namespace to a file."""
    out = {}
    for d in range(folders):
        for f in range(files):
            lines = [f"-- Level {f} of game {d}."]
            n = 0
            while n < size:
                lines.append(f"fn step{len(lines)} x int, y int -> int = (x + {d * files + f}) * {len(lines)} - y % 7")
                n += len(lines[-1]) + 1
            out[f"src/games/g{d:03}/m{f:03}.g"] = ("\n".join(lines) + "\n").encode()
    return out


def tree(kind):
    """Files by path, the folder that holds the G source and a program in it."""
    if kind == "small":
        return folder(ROOT / "tests/fixtures/garden_project"), "src", ("tests/greeting.g",)
    files = tracked()
    if kind == "large":
        files |= generated(40, 100, 3600)  # two views of it fit in sys.fs.tree.FILES
    if kind == "art":  # what no G name reaches, and a listing still looks through
        files |= {f"src/photos/p{i // 100:02}/i{i:04}.txt": b"photo %d\n" % i for i in range(3000)}
    if kind == "full":
        files |= generated(100, 117, 2000)  # nearly as many entries as one view holds
    return files, "src", ("tests/hello.g", "tests/clicker.g")


def packs(files):
    """Whole folders, each as large as one save can bring. A folder that is too
    large goes first with its files alone, then what is under it."""
    top = {}
    for path, body in files.items():
        at = top
        *way, name = path.split("/")
        for part in way:
            at = at.setdefault(part, {})
        at[name] = body

    def weigh(node):
        if isinstance(node, bytes):
            return 1, len(node) + 240
        sizes = [weigh(n) for n in node.values()]
        return sum(s[0] for s in sizes), sum(s[1] for s in sizes) + 240

    def rows(node, name, parent, out):
        out.append((parent, name, node if isinstance(node, bytes) else None))
        me = len(out)
        if not isinstance(node, bytes):
            for n in sorted(node):
                rows(node[n], n, me, out)
        return out

    def plan(node, path):
        count, size = weigh(node)
        if path and count <= PACK_FILES and size <= PACK_BYTES:
            yield path, rows(node, "-", 0, [])
            return
        if path:
            yield path, rows({n: b for n, b in node.items() if isinstance(b, bytes)}, "-", 0, [])
        for n in sorted(node):
            if not path or not isinstance(node[n], bytes):
                yield from plan(node[n], f"{path}/{n}" if path else n)

    yield from plan(top, "")


# ---- what a resolver would ask ----

WORDS = re.compile(rb'"(?:\\.|[^"\\\n])*"|--[^\n]*|[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)*')


def asks(files, source, program, listing):
    """A stand-in for a G resolver, in what it asks for and not in how it
    decides. A name is looked for from the file's own namespace outward, by
    listing each folder on the way once or by asking for the name alone. Each
    namespace that any name in a file could mean is read whole, where a
    compiler follows definitions, so this reads too much."""
    prefix = source + "/"
    have = {p[len(prefix):-2] for p in files if p.startswith(prefix) and p.endswith(".g")}
    every = [p[len(prefix):] for p in files if p.startswith(prefix)]
    dirs = {""} | {p[:i] for p in every for i, c in enumerate(p) if c == "/"}
    known, out, seen, queue = {}, [], set(), []

    def consult(name):
        """Whether there is a file or a folder for a namespace."""
        above = name.rpartition("/")[0]
        if above and not consult(above) or above not in dirs:
            return False
        if name not in known:
            known[name] = name in have or name in dirs
            if not listing:
                out.append((LOOK, name + ".g"))
                if name not in have:
                    out.append((LOOK, name))
            elif (above,) not in known:
                known[(above,)] = True
                out.append((LIST, above))
        return known[name]

    def reach(name):
        if name in have and name not in seen:
            seen.add(name)
            queue.append(name)
            out.append((READ, name + ".g"))

    for name in ("prelude", program[:-2]):
        consult(name)
        reach(name)
    for name in queue:
        text = files[prefix + name + ".g"]
        used = {w.decode() for line in re.findall(rb"^\s*use (.*)", text, re.M) for w in WORDS.findall(line)}
        for word in sorted({w.decode() for w in WORDS.findall(text) if w[:1] not in b'"-'}):
            parts = word.split(".")
            if len(parts) == 1 and word not in used:
                continue
            at = name if name != "prelude" else ""
            while True:  # outward from the file's own namespace
                if consult(f"{at}/{parts[0]}" if at else parts[0]):
                    for n in range(1, len(parts) + 1):
                        inner = (at + "/" if at else "") + "/".join(parts[:n])
                        if not consult(inner):
                            break
                        reach(inner)
                    break
                if not at:
                    break
                at = at.rpartition("/")[0]
    return out


def chain(files, source, wants):
    """What pinned_rules.note gives for Looks and Reads, absences included."""
    dirs = {p[:i] for p in files for i, c in enumerate(p) if c == "/"}
    seen = bytes(32)
    for want, path in wants:
        body = files.get(f"{source}/{path}")
        if body is not None:
            row = struct.pack("<IIq", 0, 1, len(body)) + hashlib.sha256(body).digest() + struct.pack("<q", len(body) if want == READ else 0)
        else:
            row = struct.pack("<II", 0 if f"{source}/{path}" in dirs else 1, 0) + bytes(48)
        seen = hashlib.sha256(seen + row + bytes(16)).digest()
    return seen.hex()


def frames(files, source):
    """The G files and what their constants name, as sys.review.project writes them."""
    named = set()
    for path, body in files.items():
        if path.startswith(source + "/") and path.endswith(".g"):
            named.update(re.findall(rb'blob[ \t-\r]*"([^"\n]*)"', body))
    out = bytearray()
    for path in sorted(p[len(source) + 1:] for p in files if p.startswith(source + "/")):
        own = files[f"{source}/{path}"]
        if path.endswith(".g") or path == "bindings" or b"./" + path.encode() in named or base58(blob_id(own)).encode() in named:
            name, body = path.encode(), files[f"{source}/{path}"]
            out += struct.pack("<II", len(name), len(body)) + name + body
            out += bytes(-len(out) % 8)
    return bytes(out)


# ---- the guest ----

def children():
    """The selection with which the fixture may start Home's volume program."""
    return subprocess.check_output(["python3", "-B", "tools/selection.py", "0", "_build/tests/pinned_scale.g.bin", "--bind",
                                    f"{VOLUME}=_build/tests/pinned_volume.g.bin"], cwd=ROOT, text=True).strip()


class Guest:
    def __init__(self, temp, disk, boot, memory):
        self.peer_path, self.name = f"{temp}/peer{boot}", f"pinned{os.getpid()}-{boot}"
        self.agent = BUILD / (self.name + ".sock")
        self.console = open(f"{temp}/console{boot}", "w+b")
        line = (f"console=hvc0 share=garden driver_async_probe=virtio-pci peer=0 gateway=1 first=2 {children()} -- "
                "/garden/_build/tests/pinned_scale.g.bin /garden/_build/apps/gateway.g.bin /garden/_build/apps/init.bin")
        self.vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", line, str(memory), "4",
                                    f"share={ROOT}", f"disk={disk}", f"peer={self.peer_path}", f"agent={self.agent}", "timeout=3600"],
                                   cwd=ROOT, stdin=subprocess.DEVNULL, stdout=self.console, stderr=subprocess.STDOUT,
                                   env=os.environ | {"GARDEN_BOOT_PARENT": str(os.getpid())})
        self.request, self.peaks, self.polls, self.polling = boot * 100000 + 1000, {}, 0, True
        until = time.monotonic() + 60
        while True:
            self.peer = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                self.peer.connect(self.peer_path)
                break
            except OSError:
                self.peer.close()
                if self.vm.poll() is not None or time.monotonic() > until:
                    raise RuntimeError(self.log())
                time.sleep(.05)
        self.peer.settimeout(.5)
        self.pending = b""
        assert self.line() == "ready"
        self.peer.sendall(struct.pack("<III", 0, boot, 0))
        self.mounted = self.answer()
        self.poller = threading.Thread(target=self.poll, daemon=True)
        self.poller.start()

    def log(self):
        self.console.flush()
        return Path(self.console.name).read_text(errors="replace")[-6000:]

    def poll(self):
        """The most that each program held, as the gateway tells it. A peak that
        is shorter than one answer takes can be missed."""
        while self.polling:
            run = subprocess.run([BUILD / "garden", "cells", "-n", self.name], capture_output=True, text=True)
            for cell, held in re.findall(r"^cell (\d+): [^\n]*?([\d.]+) of [\d.]+ MiB held$", run.stdout, re.M):
                self.peaks[int(cell)] = max(self.peaks.get(int(cell), 0), float(held))
            self.polls += 1
            time.sleep(.01)

    def line(self):
        until = time.monotonic() + 1800
        while b"\n" not in self.pending:
            try:
                data = self.peer.recv(65536)
            except socket.timeout:
                data = None
            if data == b"" or data is None and (time.monotonic() > until or re.search(r"cell 0: (fault|exit)|cell \d+: fault:", self.log())):
                raise RuntimeError("the guest ended early")
            self.pending += data or b""
        line, self.pending = self.pending.split(b"\n", 1)
        return line.decode()

    def answer(self):
        pairs = dict(w.split("=", 1) for w in self.line().split())
        return {k: int(v) if re.fullmatch(r"-?\d+", v) else v for k, v in pairs.items()}

    def __call__(self, op, data=b""):
        self.request += 1
        self.peaks = {}
        self.send(struct.pack("<III", op, self.request, len(data)) + data)
        return self.answer()

    def held(self, call=lambda: time.sleep(.05)):
        """The most MiB that the fixture's cells held while call was repeated
        for 40 looks at them."""
        self.peaks = {}
        until = self.polls + 41
        while self.polls < until:
            call()
        return self.peaks[0]

    def send(self, data):
        self.peer.settimeout(600)
        self.peer.sendall(data)
        self.peer.settimeout(.5)

    def ask(self, name, source, wants):
        data = struct.pack("<III", len(name), len(source), len(wants)) + name.encode() + source.encode()
        for want, path in wants:
            data += struct.pack("<II", want, len(path)) + path.encode()
        return self(ASK, data)

    def prepare(self, name, source, program, capture=False):
        """The records of a program's main (sys.compiler.prepare)."""
        root = program[:-2].replace("/", ".") + ".main"
        return self(FRAMED if capture else PREPARE, struct.pack("<II", len(name), len(source)) + (name + source + root).encode())

    def close(self):
        self.polling = False
        self.poller.join()
        self.peer.sendall(struct.pack("<III", QUIT, 0, 0))
        until = time.monotonic() + 60
        while not re.search(r"cell 0: exit 0", self.log()):
            assert time.monotonic() < until, self.log()
            time.sleep(.05)
        self.kill()  # the gateway stays. Every save was synced.

    def kill(self):
        self.polling = False
        if self.vm.poll() is None:
            self.vm.kill()
            self.vm.wait()


def entry(rows):
    data = bytearray()
    for parent, name, body in rows:
        data += struct.pack("<IIII", parent, body is not None, len(name.encode()), len(body or b"")) + name.encode() + (body or b"")
    return bytes(data)


def run(args):
    files, source, programs = tree(args.tree)
    size = sum(len(b) for p, b in files.items() if p.endswith(".g") and p.startswith(source + "/"))
    result = {"tree": args.tree, "files": len(files), "bytes": sum(map(len, files.values())), "g_bytes": size,
              "g_files": sum(p.endswith(".g") and p.startswith(source + "/") for p in files), "runs": []}
    print(json.dumps({k: v for k, v in result.items() if k != "runs"}), flush=True)

    def note(boot, what, answer, program=None):
        row = {"boot": boot, "what": what} | ({"program": program} if program else {}) | answer
        result["runs"].append(row)
        print(" ".join(f"{k}={v[:12] if isinstance(v, str) and len(v) > 40 else v}" for k, v in row.items()), flush=True)
        return answer

    with tempfile.TemporaryDirectory(dir="/tmp", prefix="pinned-") as temp:
        disk = Path(temp) / "disk"
        with disk.open("wb") as f:
            f.truncate(1 << 40)
        whole = frames(files, source)
        for boot in range(args.boots + 1):
            guest = Guest(temp, disk, boot, args.memory)
            try:
                note(boot, "mount", guest.mounted)
                if boot == 0:
                    began, total, saves = time.monotonic(), 0, 0
                    for path, rows in packs(files):
                        r = guest(PACK, struct.pack("<II", len(path.encode()), len(rows)) + path.encode() + entry(rows))
                        assert r["status"] == 0, (path, STATUS[r["status"]])
                        total, saves = total + r["us"], saves + 1
                    note(boot, "import", {"us": total, "wall_us": round((time.monotonic() - began) * 1e6), "saves": saves})
                    note(boot, "keep", guest(KEEP, b"One"))
                    guest.close()
                    continue
                # Odd boots begin with the reads and even ones with the
                # capture, so that each is measured on a cold guest.
                if boot % 2 == 0:
                    note(boot, "capture cold", guest(CAPTURE, b"One"))
                roots = {}
                # Home reaches much more of its own source than the others do.
                for program in programs + (("sys/home.g",) if args.tree == "garden" else ()):
                    for i in range(1 + args.warm):
                        cold = i == 0 and program == programs[0] and boot % 2
                        got = note(boot, f"prepare {'cold' if cold else 'warm'}", guest.prepare("One", source, program), program)
                        assert got["ok"], got
                        roots[program] = got["root"]
                    for _ in range(2):
                        got = note(boot, "prepare from a capture", guest.prepare("One", source, program, True), program)
                        assert got["root"] == roots[program] if got["ok"] else size > 20 << 20, got
                for program in programs:
                    for how in ("list", "look"):
                        wants = asks(files, source, program, how == "list")
                        reads = [w for w in wants if w[0] != LIST]
                        for i in range(1 + args.warm):
                            got = note(boot, f"{how} warm", guest.ask("One", source, wants), program)
                            assert got["pin"] == 0 and set(got["codes"]) <= {"a", "b"}, got
                        assert guest.ask("One", source, reads)["chain"] == chain(files, source, reads), "the bytes differ from the host's"
                for _ in range(2):
                    captured = note(boot, "capture warm", guest(CAPTURE, b"One"))
                if len(whole) <= 20 << 20:
                    assert captured["id"] == hashlib.sha256(whole).hexdigest(), captured
                else:
                    assert STATUS[captured["status"]] == "Full", captured
                # An ID that a constant gives, looked for among all the files.
                asset = next(p for p in files if p.startswith(source + "/") and not p.endswith((".g", "bindings")))
                for _ in range(2):
                    found = note(boot, "a literal Blob ID found", guest(FIND, base58(blob_id(files[asset])).encode()))
                    assert found["found"] >= 1
                # A person saves the program's own file, then runs it.
                path = f"{source}/{programs[0]}"
                body = files[path] + b"\n-- edited %d\n" % boot
                edit = note(boot, "edit", guest(EDIT, struct.pack("<I", len(path)) + path.encode() + body))
                assert edit["status"] == 0
                name = f"Edit{boot}"
                note(boot, "keep", guest(KEEP, name.encode()))
                wants = asks(files, source, programs[0], True)
                reads = [w for w in wants if w[0] != LIST]
                after = note(boot, "list after an edit", guest.ask(name, source, wants), programs[0])
                assert after["pin"] == 0
                assert guest.ask(name, source, reads)["chain"] == chain(files | {path: body}, source, reads)
                assert guest.ask("One", source, reads)["chain"] == chain(files, source, reads), "the old revision changed"
                edited = note(boot, "prepare after an edit", guest.prepare(name, source, programs[0]), programs[0])
                assert edited["ok"] and guest.prepare("One", source, programs[0])["root"] == roots[programs[0]]
                note(boot, "capture after an edit", guest(CAPTURE, name.encode()))
                held = {"idle": guest.held(), "reads": guest.held(lambda: guest.ask("One", source, wants)),
                        "capture": guest.held(lambda: guest(CAPTURE, b"One")),
                        "prepare": guest.held(lambda: guest.prepare("One", source, programs[0])),
                        "prepare from a capture": guest.held(lambda: guest.prepare("One", source, programs[0], True))}
                # With Main on the screen, as in Home.
                note(boot, "Main opened", guest(HOLD, b"Main"))
                held["main"] = guest.held()
                note(boot, "list beside Main", guest.ask(name, source, wants), programs[0])
                held["main and reads"] = guest.held(lambda: guest.ask(name, source, wants))
                note(boot, "MiB held", held)
                guest(HOLD)
                lost = note(boot, "service ended", guest(LOSE, programs[0].encode()))
                assert (lost["before"], lost["cut"], lost["calls"], lost["after"], lost["absent"], lost["listed"]) == (0, 8, 2, 8, 8, 8)
                guest.close()
            except BaseException:
                print(guest.log())
                raise
            finally:
                guest.kill()
        result["disk_bytes"] = disk.stat().st_blocks * 512
        subprocess.run([BUILD / "storeverify", disk], check=True, stdout=subprocess.DEVNULL)
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        (args.out / f"{args.tree}.json").write_text(json.dumps(result, indent=1) + "\n")
    print("pinned-scale: ok")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tree", choices=("small", "garden", "art", "large", "full"), default="small")
    parser.add_argument("--boots", type=int, default=2)
    parser.add_argument("--warm", type=int, default=3)
    parser.add_argument("--memory", type=int, default=4096)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--built", action="store_true", help="use the guest program that is there")
    args = parser.parse_args()
    if not args.built:
        with tempfile.TemporaryDirectory(prefix="pinned-src-") as temp:
            import_module("pinned-reads").build(Path(temp) / "src", "pinned_scale", **{VOLUME: "pinned_volume"})
    run(args)


if __name__ == "__main__":
    main()
