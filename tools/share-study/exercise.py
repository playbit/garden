#!/usr/bin/env python3
"""G4 two-installation experiment. Run from the repo root after gmake."""
from contextlib import contextmanager
from dataclasses import dataclass, replace
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from uuid import uuid4

sys.path.insert(0, "tools")
from blobid import base58, blob_id, public_id

BUILD = Path("_build")
FIXTURE = Path("tools/share-study")
APPS = "/garden/_build/apps"
PROGRAMS = ("player", "exporter", "gain", "tone")
CLOCK = time.monotonic
HEADER = 1280  # sys_boot_slot, used only as an existing inventory of checked bindings


def digest(data):
    return sha256(data).digest()


def garden(vm, *args, data=None, binary=False):
    p = subprocess.run([BUILD / "garden", args[0], "-n", vm.name, *args[1:]], env=vm.env,
                       input=data, capture_output=True, timeout=180)
    if p.returncode:
        raise RuntimeError((args, p.stdout[-400:], p.stderr[-600:]))
    return p.stdout if binary else p.stdout.decode().strip()


class Machine:
    def __init__(self, work, role):
        self.name = role + uuid4().hex[:8]
        self.home = work / role
        self.home.mkdir()
        self.env = dict(os.environ, GARDEN_PROFILE=str(self.home))
        self.disk = self.home / "disk.img"
        with self.disk.open("xb") as f:
            f.truncate(512 << 20)
        self.socket = BUILD / (self.name + ".sock")

    @contextmanager
    def services(self, storage=False):
        link = BUILD / (self.name + ".store.img")
        link.symlink_to(self.disk)
        args = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
        if storage:
            args = ["buildport=0", "fs=2", *args, "_build/apps/fs.g.bin"]
        try:
            garden(self, "boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1", *args)
            yield
        finally:
            if (BUILD / (self.name + ".pid")).exists():
                garden(self, "halt")
            link.unlink(missing_ok=True)

    def command(self, image, line):
        return [BUILD / "vzrun", BUILD / "linux/Image", self.home / (image + ".cpio"),
                "console=hvc0 driver_async_probe=virtio-pci " + line, "512", "2",
                "disk=" + str(self.disk), "timeout=90"]

    @contextmanager
    def cache(self):
        cmd = self.command("cache", f"gateway=0 first=1 -- {APPS}/gateway.g.bin {APPS}/init.bin")
        log = self.home / "cache.log"
        with log.open("wb") as out, subprocess.Popen(
                [*cmd, "agent=" + str(self.socket)], env=self.env, stdout=out, stderr=out) as vm:
            try:
                until = CLOCK() + 20
                while not self.socket.exists():
                    if vm.poll() is not None or CLOCK() > until:
                        raise RuntimeError(log.read_text()[-1200:])
                    time.sleep(.02)
                garden(self, "ping")
                try:
                    yield
                finally:
                    garden(self, "halt")
                    assert vm.wait(timeout=15) == 0
            finally:
                if vm.poll() is None:
                    vm.kill()
                self.socket.unlink(missing_ok=True)
        assert "cc-service:" not in log.read_text()

    def direct(self, image, line):
        lines = []
        self.used = None
        # vzrun has a 90 s timeout. Time to the first visible note,
        # excluding the rest of the program and shutdown.
        with subprocess.Popen(self.command(image, line), env=self.env, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as vm:
            for line in vm.stdout:
                if "Music Box: play " in line and self.used is None:
                    self.used = CLOCK()
                lines.append(line)
        log = "".join(lines)
        assert vm.returncode == 0 and "cc-service:" not in log, log[-1400:]
        return log


def archive(vm, tag, files):
    rows = [line for line in (BUILD / "loader.list").read_text().splitlines()
            if line.split()[1] in ("/dev", "/dev/console", "/proc", "/cell", "/init")]
    if files:
        rows += [f"dir {name} 0755 0 0" for name in ("/garden", "/garden/_build", APPS)]
    rows += [f"file {APPS}/{name} {path} 0444 0 0" for name, path in files.items()]
    manifest = vm.home / (tag + ".list")
    manifest.write_text("\n".join(rows) + "\n")
    with (vm.home / (tag + ".cpio")).open("wb") as out:
        subprocess.run([BUILD / "linux/gen_init_cpio", manifest], stdout=out, check=True)


def receiver(b):
    # Local fixture, built before A has any source. Even the cache management
    # image lacks Source, the compiler, the build grants and a host share.
    b.env["GARDEN_BUILD_PORT"] = "0"
    b.pending = None  # the operator can retain one verified inventory across a pause
    archive(b, "cache", {p: BUILD / "apps" / p for p in ("gateway.g.bin", "init.bin")})
    tree = b.home / "src"
    shutil.copytree("src", tree)
    shutil.copy(FIXTURE / "receiver.g", tree)
    for entry in ("main", "check"):
        source = b.home / (entry + ".c")
        with source.open("wb") as out:
            subprocess.run([BUILD / "lang", "build", tree, "receiver." + entry], stdout=out, check=True)
        subprocess.run(["sh", "-ec", """
            . ./_build/app.env
            $APP_CC -c "$2/pin.c" -o "$1/pin.o"
            $APP_CC -c "$3" -o "$1/read.o"
            $APP_LD -Wl,--wrap=cell_cached_program $APP_OBJS "$1/pin.o" "$1/read.o" -o "$1/app.elf"
            $APP_OBJCOPY -O binary "$1/app.elf" "$1/app.bin"
        """, "receiver", b.home, FIXTURE, source], check=True)
        archive(b, entry, {"init.bin": b.home / "app.bin"})
    b.target = (b.home / "app.bin").read_bytes()[20:56]  # ISA and embedded runtime


def staged(a):
    # The ordinary operator listing, without dropping any dependency pairs.
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(10)
        sock.connect(str(a.socket))
        sock.sendall(struct.pack("<II", 19, 0))
        with sock.makefile("rb") as f:
            for i in range(3):
                assert struct.unpack("<III", f.read(12)) == (112, 1288, i)
                row = f.read(1284)[4:]
            assert struct.unpack("<II", f.read(8)) == (128, 48)
            f.read(48)
            assert struct.unpack("<IIIIq", f.read(24)) == (107, 16, 19, 0, 3)
    return row


def binding(header, table):
    count = len(table) // 64
    return digest(b"GRDNBOOT4" + header[40:140] + table + header[204:205] + header[172:172 + 2 * count])


def pairs(header):
    assert len(header) == HEADER and header[:8] == b"GRDNSLOT"
    assert struct.unpack_from("<II", header, 8) == (4, 1)
    count, = struct.unpack_from("<I", header, 136)
    assert count == len(PROGRAMS)
    table = header[256:256 + count * 64]
    assert binding(header, table) == header[140:172]
    rows = list(struct.iter_unpack("32s32s", table))
    assert len(dict(rows)) == count
    return rows


def prepare(a, tree, variant=False):
    if not variant:
        garden(a, "src", "import", tree)
    h, p, _ = garden(a, "src", "hash", "main", "player.main").split()
    if variant:
        # Keep main, H and every P fixed. An equal structural type with
        # another diagnostic spelling gives the same code different bytes.
        garden(a, "collect")
        garden(a, "src", "open", "main", "variant")
        other = (tree / "exporter.g").read_bytes().replace(b"Count", b"Total")
        garden(a, "src", "put", "variant", "exporter", data=other)
        garden(a, "src", "build", "exporter.main", "variant")
    start = CLOCK()
    garden(a, "stage", h)
    elapsed = CLOCK() - start
    header = staged(a)
    assert header[40:72].hex() == h and header[256:288].hex() == p
    bindings = dict(pairs(header))
    images = {}
    for name in PROGRAMS:
        entry = name + ".main"
        code = bytes.fromhex(garden(a, "src", "hash", "main", entry).split()[1])
        path = garden(a, "src", "build", entry, "main").splitlines()[-1]
        image = Path(path).read_bytes()
        assert digest(image) == bindings[code]
        images[name] = image
    print("stage", round(elapsed * 1000), "ms H", h, "binding", header[140:172].hex(), flush=True)
    assert len(images) == len(bindings) and len(set(map(digest, images.values()))) == len(bindings)
    return header, images


@dataclass(frozen=True)
class Request:
    # Fixed entry player.main, default aarch64 stage recipe throughout.
    source: bytes
    code: bytes
    argument: bytes
    target: bytes
    toolchain: bytes


@dataclass(frozen=True)
class Result:
    # A direct handoff in this process only. The test owner vouches for
    # this association, the blob store only gets immutable public bytes.
    request: Request
    header: bytes
    sizes: tuple


def describe(header, images):
    root = images["player"]
    assert root[-140:-132] == b"GRNPRG4\0" and root[-132:-100] == header[256:288]
    sizes = {digest(image): len(image) for image in images.values()}
    # build_toolchain in cell/build_cache.h, with the checkout's default SDK.
    toolchain = digest(b"garden-g2-v2" + digest((BUILD / "apps/source.bin").read_bytes())
                       + digest((BUILD / "native/guest/compiler.bin").read_bytes())
                       + (BUILD / "cc-files.digest").read_bytes())
    request = Request(header[40:72], root[-132:-100], root[-100:-68], root[20:56], toolchain)
    return Result(request, digest(header), tuple(sizes[b] for _, b in pairs(header)))


def publish(storage, known, header, images):
    for name, data in [*images.items(), ("header", header)]:
        key = base58(blob_id(data))
        if key not in known:
            assert garden(storage, "blob", "put", "-", data=data) == key
            print("put", name, len(data), key)
            known.add(key)


def inventory(b):
    listing = garden(b, "binaries")
    sizes = {bytes.fromhex(d): int(n) for d, n in re.findall(r"binary (\w+): (\d+) bytes", listing)}
    pins = {name: bytes.fromhex(d) for name, d in re.findall(r"pin ([\w-]+): (\w+)", listing)}
    return sizes, pins


class Refused(Exception):
    pass


def fetch(b, storage, requested, approved, offered, reads, interrupt=False):
    if requested != offered.request:
        raise Refused("stale")
    if approved != offered:
        raise Refused("unapproved")

    assert requested.target == b.target
    with b.cache():
        sizes, pins = inventory(b)

        def get(key, size, pin):
            if key not in sizes:
                start = CLOCK()
                data = garden(storage, "blob", "read", base58(public_id(size, key)), binary=True)
                assert len(data) == size and digest(data) == key and size < 2 << 20
                reads.append((key, size, CLOCK() - start))
                path = b.home / "incoming"
                path.write_bytes(data)
                try:
                    assert key.hex() in garden(b, "push", path)
                finally:
                    path.unlink()
                sizes[key] = size
                if pin == "candidate":
                    b.pending = data
            assert sizes[key] == size
            if pins.get(pin) != key:
                garden(b, "pin", pin, key.hex())

        get(approved.header, HEADER, "candidate")
        header = b.pending
        assert digest(header) == approved.header
        rows = pairs(header)
        assert header[40:72] == requested.source and rows[0][0] == requested.code
        for i, (_, key) in enumerate(rows):
            get(key, approved.sizes[i], "keep-" + key.hex())
            if interrupt and i == 0:
                return

    # Check the Program on a fresh VM. The opener drops temporary Images
    # on both paths. A refusal leaves the old selection in place.
    log = b.direct("check", f"first=0 -- {APPS}/init.bin")
    if "receiver: refused" in log:
        assert "receiver: admitted" not in log and "Music Box:" not in log
        raise Refused("incompatible")
    assert "receiver: admitted 4" in log and "cell 11: exit 0:" in log, log[-1400:]
    with b.cache():
        garden(b, "pin", "music", approved.header.hex())
        garden(b, "unpin", "candidate")
        for pin, key in pins.items():
            if pin.startswith("keep-") and key not in dict(rows).values():
                garden(b, "unpin", pin)
    b.pending = None


def play(b, visit, sample):
    log = b.direct("main", f"first=0 -- {APPS}/init.bin")
    check_play(log, visit, sample)
    assert "receiver: completed" in log


def check_play(log, visit, sample):
    assert f"Music Box: play {visit} note 440\n" in log and "cell 11: exit 0:" in log, log[-1800:]
    if sample:
        assert f"export worker: visit {visit-1}\n" in log and f"Music Box: export {sample}\n" in log, log[-1800:]
    else:
        assert "export worker:" not in log and "Music Box: export" not in log
    print("play", visit, "export", sample)


def collect(b, result, images):
    with b.cache():
        print(garden(b, "collect"))
        sizes, pins = inventory(b)
        assert pins["music"] == result.header
        assert set(sizes) == {result.header, *map(digest, images.values())}, (sizes, pins)


def changed(old, new):
    return [name for name in new if new[name] != old.get(name)]


def report(label, reads, elapsed, images, previous):
    names = changed(previous, images)
    assert len(reads) == len(names) + 1 and reads[0][1] == HEADER
    assert {k for k, _, _ in reads[1:]} == {digest(images[n]) for n in names}
    print(label, names, len(reads), "reads", sum(n for _, n, _ in reads), "bytes",
          round(1000 * sum(t for _, _, t in reads)), "read ms", round(1000 * elapsed), "ms to play")


def faults(b, storage, known, header, images, current):
    # A negative fixture only. Keep valid content hashes and a valid
    # binding, but name a worker for a runtime B does not have.
    worker = bytearray(images["exporter"])
    worker[24] ^= 1  # SYS_BINARY_RUNTIME
    broken = dict(images, exporter=bytes(worker))
    changed = header.replace(digest(images["exporter"]), digest(worker))
    table = changed[256:256 + 64 * len(images)]
    invalid = changed[:140] + binding(changed, table) + changed[172:]
    bad = describe(invalid, broken)
    assert bad.request == current.request
    # Inject loss at the provider. Even a separately approved result
    # cannot fall back to the installed executable of the same code.
    publish(storage, known, invalid, {})
    try:
        fetch(b, storage, bad.request, bad, bad, [])
        raise AssertionError("missing worker accepted")
    except RuntimeError as error:
        assert "no blob " + base58(blob_id(worker)) in str(error), error
        print("missing worker refused")
    with b.cache():
        assert inventory(b)[1]["music"] == current.header
    publish(storage, known, invalid, broken)
    try:
        fetch(b, storage, bad.request, bad, bad, [])
        raise AssertionError("incompatible worker accepted")
    except Refused as error:
        assert str(error) == "incompatible"
        print("worker runtime refused")
    with b.cache():
        _, pins = inventory(b)
        assert pins["music"] == current.header
        garden(b, "unpin", "candidate")
        garden(b, "unpin", "keep-" + digest(worker).hex())
    collect(b, current, images)


def exercise(tmp):
    a, b, storage = (Machine(tmp, role) for role in ("builder", "reader", "kept"))
    receiver(b)
    with b.cache():
        assert "0 binaries, 0 pins" in garden(b, "binaries")
    archive(a, "local", {})
    tree = tmp / "src"
    shutil.copytree(FIXTURE / "music", tree)
    shutil.copy("src/sys/platform.g", tree)
    shutil.copy("src/prelude.g", tree)
    known = set()
    for i in range(2):
        if i:
            gain = tree / "gain.g"
            gain.write_text(gain.read_text().replace("reply 2", "reply 3"))
        with a.services(), storage.services(storage=True):
            header, images = prepare(a, tree)
            choice = describe(header, images)
            publish(storage, known, header, images)
        start = CLOCK()
        log = a.direct("local", "system=" + choice.request.source.hex())
        check_play(log, i + 1, 1320 if i else None)
        assert "bootstrap: G root ready" in log
        print("local ms to play", round(1000 * (a.used - start)))
        with storage.services(storage=True):
            reads = []
            start = CLOCK()
            fetch(b, storage, choice.request, choice, choice, reads)
            play(b, 3 if i else 1, 1320 if i else None)
            if i:
                assert changed(previous, images) == ["player", "exporter", "gain"]
            report("incremental" if i else "cold", reads, b.used - start, images, previous if i else {})
            collect(b, choice, images)
        if not i:
            play(b, 2, 880)
            previous, first, old = images, header, choice

    with a.services(), storage.services(storage=True):
        other, variant = prepare(a, tree, variant=True)
        alternate = describe(other, variant)
        assert replace(choice, header=alternate.header) == alternate and choice.header != alternate.header
        assert [p for p, _ in pairs(header)] == [p for p, _ in pairs(other)]
        assert changed(images, variant) == ["exporter"]
        publish(storage, known, other, variant)
    with storage.services(storage=True):
        for request, offered, why in [
                (old.request, choice, "stale"),
                (replace(choice.request, toolchain=bytes(32)), choice, "stale"),
                (choice.request, alternate, "unapproved")]:
            reads = []
            try:
                fetch(b, storage, request, choice, offered, reads)
                raise AssertionError(why)
            except Refused as error:
                assert str(error) == why and not reads
                print("rejected", why)
        collect(b, choice, images)
        reads = []
        start = CLOCK()
        fetch(b, storage, alternate.request, alternate, alternate, reads)
        play(b, 4, 1320)
        report("same source", reads, b.used - start, variant, images)
        collect(b, alternate, variant)

        # Return to the first approved result. Stop after one new executable.
        # The requesting process retains the checked inventory across the stop.
        reads = []
        start = CLOCK()
        fetch(b, storage, old.request, old, old, reads, interrupt=True)
        assert len(reads) == 2
        with b.cache():
            garden(b, "collect")
            sizes, pins = inventory(b)
            assert pins["music"] == alternate.header and reads[1][0] in sizes
        play(b, 5, 1320)
        fetch(b, storage, old.request, old, old, reads)
        play(b, 6, 880)
        report("resumed", reads, b.used - start, previous, variant)
        collect(b, old, previous)
        faults(b, storage, known, first, previous, old)
    play(b, 7, 880)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run with Python assertions enabled")
    with tempfile.TemporaryDirectory() as work:
        exercise(Path(work))
