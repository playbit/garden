#!/usr/bin/env python3
"""What a second Garden on one Mac costs when both read one large public input.

Three arrangements of the same payload, read whole by two guests:
  private  each guest fetches the v2 range into its own store
  cache    the same, through a host cache of verified objects
  backing  each guest's store is an APFS clone of a store that holds
           nothing but the payload, sealed once as a v1 blob
--faults runs the failures of the last two in place of the comparison."""
import argparse
from contextlib import contextmanager
import ctypes
import fcntl
import hashlib
import importlib.util
import json
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CHUNK = 2 << 20
F_LOG2PHYS_EXT = 65
libc = ctypes.CDLL(None, use_errno=True)

spec = importlib.util.spec_from_file_location("paging", ROOT / "tests/blob-paging.py")
paging = importlib.util.module_from_spec(spec)
spec.loader.exec_module(paging)
ap, blob, whole = paging.ap, paging.blob, paging.whole

# struct rusage_info_v4 after its 16-byte uuid (sys/resource.h)
USAGE = """user system pkg_idle interrupts pageins wired resident footprint start exit
    child_user child_system child_pkg child_interrupts child_pageins child_elapsed disk_read disk_written
    cpu_default cpu_maintenance cpu_background cpu_utility cpu_legacy cpu_initiated cpu_interactive
    billed serviced logical_writes peak instructions cycles billed_energy serviced_energy interval_peak
    runnable""".split()


def usage(pid):
    raw = (ctypes.c_uint64 * (2 + len(USAGE)))()
    if libc.proc_pid_rusage(pid, 4, raw):
        raise OSError(ctypes.get_errno(), "proc_pid_rusage")
    r = dict(zip(USAGE, raw[2:]))
    base = (ctypes.c_uint32 * 2)()
    libc.mach_timebase_info(base)
    r["cpu"] = (r["user"] + r["system"]) * base[0] / base[1] / 1e9
    return r


def data_runs(fd):
    size, pos = os.fstat(fd).st_size, 0
    while pos < size:
        try:
            pos = os.lseek(fd, pos, os.SEEK_DATA)
        except OSError:  # ENXIO, a hole to the end
            return
        end = os.lseek(fd, pos, os.SEEK_HOLE)
        yield pos, end
        pos = end


def extents(path):
    """The file's allocated bytes as (device offset, length). Clones name the same ones."""
    fd = os.open(path, os.O_RDONLY)
    try:
        for pos, end in data_runs(fd):
            while pos < end:
                got = fcntl.fcntl(fd, F_LOG2PHYS_EXT, struct.pack("<Iqq", 0, end - pos, pos))
                _, n, device = struct.unpack("<Iqq", got)
                n = min(n, end - pos)
                assert n > 0
                yield device, n
                pos += n
    finally:
        os.close(fd)


def allocated(*paths):
    """Bytes of the disk that these files and directories hold, each counted once."""
    files = [f for p in paths if p.exists() for f in (p.iterdir() if p.is_dir() else [p])]
    total, reached = 0, -1
    for start, n in sorted(e for f in files for e in extents(f)):
        end = start + n
        total += max(0, end - max(start, reached))
        reached = max(reached, end)
    return total


def host_cached(path):
    """Bytes of the file in the Mac's page cache, which a clone does not share."""
    libc.mmap.restype = ctypes.c_void_p
    libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int64]
    libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p]
    libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
    page, pages, fd = mmap.PAGESIZE, 0, os.open(path, os.O_RDONLY)
    try:
        for start, end in data_runs(fd):
            start, n = start // page * page, end - start // page * page
            at = libc.mmap(None, n, mmap.PROT_READ, mmap.MAP_SHARED, fd, start)
            assert at != ctypes.c_void_p(-1).value, os.strerror(ctypes.get_errno())
            seen = ctypes.create_string_buffer((n + page - 1) // page)
            assert libc.mincore(at, n, seen) == 0
            pages += sum(b & 1 for b in seen.raw)
            libc.munmap(at, n)
    finally:
        os.close(fd)
    return pages * page


def clone(source, dest):
    if libc.clonefile(os.fsencode(source), os.fsencode(dest), 0):
        raise OSError(ctypes.get_errno(), "clonefile", str(dest))


class Payload:
    """The input's two names and the objects a v2 reader asks for."""

    def __init__(self, tmp, path):
        self.path, self.size = path, path.stat().st_size
        digests, body = [], hashlib.sha256()
        with path.open("rb") as f:
            while part := f.read(CHUNK):
                digests.append(hashlib.sha256(part).digest())
                body.update(part)
        manifest = b"".join(digests)
        self.root = hashlib.sha256(manifest).hexdigest()
        descriptor = struct.pack("<8sQqq32s", b"GRDNBLB2", self.size, 0, 0, bytes.fromhex(self.root))
        self.chunks = [blob.blob_key(d) for d in digests]
        self.v1 = whole.base58(whole.public_id(self.size, body.digest()))
        self.v2 = blob.blob_key(hashlib.sha256(descriptor).digest())
        self.index = tmp / (path.name + ".index")
        with self.index.open("w") as f:
            for i, d in enumerate(digests):
                n = min(CHUNK, self.size - i * CHUNK)
                f.write(f"{self.chunks[i]} {d.hex()} {i * CHUNK} {n}\t{path}\n")
            for name, data in (("manifest", manifest), ("descriptor", descriptor)):
                meta = tmp / f"{path.name}.{name}"
                meta.write_bytes(data)
                digest = hashlib.sha256(data).digest()
                f.write(f"{blob.blob_key(digest)} {digest.hex()} 0 {len(data)}\t{meta}\n")


def generate(path, size):
    """Bytes with no holes and no two chunks alike."""
    with path.open("wb") as f:
        for i in range((size + CHUNK - 1) // CHUNK):
            f.write(hashlib.shake_256(b"shared storage" + struct.pack("<Q", i)).digest(min(CHUNK, size - i * CHUNK)))
    return path


def reader(tree, tmp, name, ident, payload, passes=2):
    # The digest of the chunks' digests is the v2 manifest's, whichever ID names the bytes.
    (tree / (name + ".g")).write_text(f'''const B str = blob "{ident}"
fn main = {{
    assert B.len == {payload.size}
    for pass in 0..{passes} {{
        let start = monotime ()
        var list = buffer byte
        var pos = 0
        while pos < B.len {{
            let end = if B.len - pos < {CHUNK} then B.len else pos + {CHUNK}
            for b in sha256 B[pos..end] {{ push list b }}
            pos = end
        }}
        let root = sha256 list
        let took = int (monotime () - start)
        print "scanned " pass " in " took " ns: " (sys.fs.shared.hex root) "\\n"
    }}
}}
''')
    subprocess.run([sys.executable, "-B", "tools/programs.py", "--build", tmp, "--inputs", BUILD / "native",
                    "--tree", tree, f"{name}.main={name}.bin"], cwd=ROOT, check=True)
    return tmp / (name + ".bin")


class Server:
    """The origin. With a directory it is the host's cache in front of the origin."""

    def __init__(self, tmp, host, binary, payload, cache=None):
        self.control = Path(tempfile.mkdtemp(prefix="origin-", dir=tmp))
        self.cache = cache
        self.proc = subprocess.Popen(
            [binary, "-test.run=^TestRangeCache$", "-test.timeout=0"], stdout=subprocess.PIPE, text=True,
            env={**os.environ, "GARDEN_TEST_CONTROL": str(self.control), "GARDEN_TEST_CACHE": str(cache or ""),
                 "GARDEN_TEST_INDEX": str(payload.index), "GARDEN_TEST_LISTEN": f"{host}:0",
                 "GARDEN_TEST_CERT": str(tmp / "tls.crt"), "GARDEN_TEST_KEY": str(tmp / "tls.key")})
        line = self.proc.stdout.readline().strip()
        if not line.startswith(host + ":"):
            self.stop()
            raise RuntimeError(f"the origin did not start: {line}")
        self.base = f"https://garden.test:{line.rsplit(':', 1)[1]}/objects"

    def transfers(self, what):
        rows = [line.split() for line in (self.control / "transfers").read_text().splitlines()]
        return [(key, int(n)) for kind, key, n in rows if kind == what]

    def total(self, what):
        return sum(n for _, n in self.transfers(what))

    @contextmanager
    def flag(self, name, key=""):
        path = self.control / name
        path.write_text(key)
        yield
        path.unlink()

    def stop(self):
        self.proc.kill()
        self.proc.wait()


class Guest:
    def __init__(self, tmp, host, port, disk):
        self.tmp, self.host, self.port, self.disk = tmp, host, port, disk
        self.name = "sh" + secrets.token_hex(4)
        self.console = BUILD / (self.name + ".console")
        self.link = BUILD / (self.name + ".store.img")
        self.live, self.pids = [], []
        if not disk.exists():
            with disk.open("wb") as f:
                f.truncate(1 << 40)
        self.link.symlink_to(disk)

    def cli(self, op, *args, check=True):
        return ap.pong.garden(op, self.name, *map(str, args), check=check)

    def boot(self, base=None):
        """With a read base the guest has the network, else it has none."""
        roles = ["offscreen=1", "service=0", "buildport=0", "gateway=0", "source=1", "fs=2"]
        bins = ["gateway.g.bin", "source.bin", "fs.g.bin"]
        if base:
            roles += ["quic=3", "gardenap=4", "vault=5", "apsetup=1", "mac=" + ap.guest_mac("shared" + self.name)]
            bins += ["quicprovider.g.bin", "gardenap.g.bin", "vault.g.bin"]
        ap.boot_guest(self.live, self.name, *roles, *["_build/apps/" + b for b in bins])
        if base:
            marker = b"Garden AP profile unlocked"
            before = ap.count_log(self.name, marker)
            subprocess.run(["node", ROOT / "host/macos/profile.mjs", BUILD / (self.name + ".sock"), self.host,
                            self.port, "garden.test", self.tmp / "tls.crt", self.tmp / "reader.unlock"],
                           check=True, timeout=60, env={**os.environ, "GARDEN_BLOB_READ_BASE": base})
            ap.wait_log(self.name, marker, seconds=30, count=before + 1)
        # Guest time and the disk's I/O are the framework helper's, which holds the image.
        held = subprocess.run(["lsof", "-t", "--", str(self.disk)], capture_output=True, text=True).stdout.split()
        self.pids = [int(p) for p in held]
        assert self.pids, f"no process holds {self.disk}"
        return self

    def halt(self):
        ap.halt_guests(self.live)
        self.live.clear()

    def start(self, binary):
        self.scans = ap.count_log(self.name, b"scanned ")
        self.before = self.counters()
        self.cli("push", binary)
        self.cli("start", hashlib.sha256(binary.read_bytes()).hexdigest(), "reader")

    def counters(self):
        rows = [usage(p) for p in self.pids]
        return {k: sum(r[k] for r in rows) for k in ("cpu", "disk_read", "disk_written", "footprint")}

    def finish(self, payload, passes=2):
        ap.wait_log(self.name, b"scanned ", seconds=60 + payload.size / (8 << 20), count=self.scans + passes)
        lines = re.findall(r"scanned \d in (\d+) ns: ([0-9a-f]{64})", self.console.read_text(errors="replace"))
        seconds = [int(ns) / 1e9 for ns, digest in lines[self.scans:] if digest == payload.root]
        assert len(seconds) == passes, lines
        after = self.counters()
        # The disk's counts are the VM's since it started, so a boot's own writes are in them.
        return {"seconds": seconds, "cpu": after["cpu"] - self.before["cpu"],
                "written": after["disk_written"], "read": after["disk_read"],
                "footprint": after["footprint"], "host cached": host_cached(self.disk)}

    def scan(self, binary, payload):
        self.start(binary)
        return self.finish(payload)

    def refused(self, binary, cause):
        """The console gives this cause, and the reader prints no scan."""
        before = ap.count_log(self.name, cause.encode())
        self.start(binary)
        ap.wait_log(self.name, cause.encode(), seconds=40, count=before + 1)
        assert ap.count_log(self.name, b"scanned ") == self.scans

    def free(self):
        return blob.capacity(self.disk) * 4096

    def close(self):
        self.halt()  # When this fails the guest may still run, and garden halt cut=1 needs its files.
        for path in BUILD.glob(self.name + ".*"):
            if path.suffix != ".console":
                path.unlink()


class Bench:
    def __init__(self, tmp, host, port, binary, payload):
        self.tmp, self.host, self.port, self.binary, self.payload = tmp, host, port, binary, payload
        self.tree = tmp / "src"
        self.tree.mkdir()
        for name in ("prelude.g", "std", "std.g", "sys", "sys.g"):
            if (ROOT / "src" / name).exists():
                (self.tree / name).symlink_to(ROOT / "src" / name)
        self.v1 = reader(self.tree, tmp, "whole", payload.v1, payload)
        self.v2 = reader(self.tree, tmp, "range", payload.v2, payload)
        self.open = []

    def server(self, cache=None):
        s = Server(self.tmp, self.host, self.binary, self.payload, cache)
        self.open.append(s.stop)
        return s

    def guest(self, disk):
        g = Guest(self.tmp, self.host, self.port, self.tmp / disk)
        self.open.append(g.close)
        return g

    def template(self, name):
        """A store that has only ever held the payload: no vault, no account, no network."""
        g = self.guest(name)
        g.boot()
        start = time.monotonic()
        put = subprocess.run([ap.pong.CLI, "blob", "-n", g.name, "put", self.payload.path], cwd=ROOT,
                             capture_output=True, text=True, check=True)
        assert put.stdout.strip() == self.payload.v1
        took = time.monotonic() - start
        g.halt()
        return g.disk, took

    def close(self):
        errors = []
        for end in reversed(self.open):
            try:
                end()
            except (OSError, RuntimeError) as error:
                errors.append(str(error))
        if errors:
            raise RuntimeError("; ".join(errors))


def compare(b, kind):
    """One guest reads, then a second joins, then both restart with no network, then one is deleted."""
    print(f"-- {kind}", flush=True)
    rows, layers, server = {}, [], None
    disks = [f"{kind}-a", f"{kind}-b"]
    binary = b.v2
    if kind == "backing":
        binary = b.v1
        base, rows["seal seconds"] = b.template("template")
        layers = [base]
        for d in disks:
            clone(base, b.tmp / d)
    else:
        cache = None
        if kind == "cache":
            cache = b.tmp / "cache"
            cache.mkdir()
            layers = [cache]
        server = b.server(cache)
    rows["shared layer"] = allocated(*layers)
    guests = [b.guest(d) for d in disks]
    files = layers + [g.disk for g in guests]
    held = allocated(*files) if kind == "backing" else 0
    for step, g in zip(("first", "second"), guests):
        moved = server.total("upstream") if server else 0
        spent = usage(server.proc.pid)["cpu"] if server else 0
        g.boot(server.base if server else None)
        row = g.scan(binary, b.payload)
        g.halt()
        now = allocated(*files)
        row["upstream"] = server.total("upstream") - moved if server else 0
        if server:
            host = usage(server.proc.pid)
            row["server cpu"], row["server footprint"] = host["cpu"] - spent, host["footprint"]
        row["disk added"], held = now - held, now
        rows[step] = row
    rows["disk"] = held
    rows["free"] = [g.free() for g in guests]
    for g in guests:
        g.boot()
    for g in guests:
        g.start(binary)
    rows["restarted together"] = [g.finish(b.payload) for g in guests]
    for g in guests:
        g.halt()
    rows["disk after restart"] = allocated(*files)
    # The survivor keeps every byte when the other store and the shared layer go.
    guests[0].close()
    guests[0].disk.unlink()
    for p in layers:
        shutil.rmtree(p) if p.is_dir() else p.unlink()
    rows["disk of the survivor"] = allocated(guests[1].disk)
    guests[1].boot()
    rows["survivor"] = guests[1].scan(binary, b.payload)
    guests[1].halt()
    guests[1].disk.unlink()
    return rows


def show(kind, rows):
    def mb(n):
        return f"{n / 1e6:.3f} MB"

    print(f"{kind}: disk {mb(rows['disk'])}, after a restart {mb(rows['disk after restart'])}, "
          f"free in each volume {rows['free']}")
    if "seal seconds" in rows:
        print(f"  the backing: {mb(rows['shared layer'])}, sealed in {rows['seal seconds']:.2f} s")
    last = rows["restarted together"]
    for name, r in [("first", rows["first"]), ("second", rows["second"]), ("restarted a", last[0]),
                    ("restarted b", last[1]), ("survivor", rows["survivor"])]:
        line = (f"  {name:11} {r['seconds'][0]:8.3f} s, again {r['seconds'][1]:.3f} s, guest cpu {r['cpu']:.2f} s, "
                f"wrote {mb(r['written'])}, read {mb(r['read'])}, memory {mb(r['footprint'])}, "
                f"Mac's cache {mb(r['host cached'])}")
        if "disk added" in r:
            line += f", upstream {mb(r['upstream'])}, disk added {mb(r['disk added'])}"
        if "server cpu" in r:
            line += f", server cpu {r['server cpu']:.2f} s, memory {mb(r['server footprint'])}"
        print(line)
    print(f"  disk of the survivor {mb(rows['disk of the survivor'])}", flush=True)


def damage(disk, marker):
    with disk.open("r+b") as f:
        for start, end in list(data_runs(f.fileno())):
            start = start // mmap.ALLOCATIONGRANULARITY * mmap.ALLOCATIONGRANULARITY
            with mmap.mmap(f.fileno(), end - start, offset=start) as image:
                at = image.find(marker)
                if at >= 0:
                    image[at] ^= 1
                    return
    raise AssertionError("the marker is not on the disk")


def cache_faults(b):
    p, cache = b.payload, b.tmp / "cache"
    cache.mkdir()
    s = b.server(cache)
    one, two, three, four = [b.guest(f"fault-{i}") for i in range(4)]
    for g in (one, two):
        g.boot(s.base)
    with s.flag("hold", p.chunks[0]):
        for g in (one, two):
            g.start(b.v2)
        paging.until(lambda: s.transfers("asked").count((p.chunks[0], 0)) == 2, "both guests to ask", 25)
    for g in (one, two):
        g.finish(p)
        g.halt()
    assert s.transfers("asked").count((p.chunks[0], 0)) == 2, "one guest asked twice"
    upstream = s.transfers("upstream")
    assert len(upstream) == len(set(upstream)) == len(p.chunks) + 2, upstream
    print("two guests miss the same object together: one fetch, and one for each other object", flush=True)

    raw = hashlib.sha256((b.tmp / (p.path.name + ".descriptor")).read_bytes()).hexdigest()
    lost, wrong, bad = p.chunks[2], p.chunks[4], p.chunks[6]
    three.boot(s.base)
    (cache / lost).unlink()
    with s.flag("origin-down", lost):
        three.refused(b.v2, f"remote blob {raw} offset {2 * CHUNK} Unavailable")
    assert not (cache / lost).exists()
    print("missing at the origin: the reader ends Unavailable, nothing is cached", flush=True)
    with s.flag("damage", wrong):
        three.refused(b.v2, f"remote blob {raw} offset {4 * CHUNK} Damaged")
    print("a cache that serves wrong bytes: the guest ends the reader Damaged", flush=True)
    (cache / bad).write_bytes(bytes(CHUNK))
    three.scan(b.v2, p)
    three.halt()
    assert s.transfers("dropped") == [(bad, CHUNK)]
    assert sorted(s.transfers("upstream")[len(upstream):]) == sorted([(lost, CHUNK), (bad, CHUNK)])
    print("both mended: the scan finishes, a damaged cache file is dropped and fetched again", flush=True)

    four.boot(s.base)
    seen, before = len(s.transfers("served")), len(s.transfers("upstream"))
    four.start(b.v2)
    paging.until(lambda: len(s.transfers("served")) >= seen + 4, "the fourth reader's first objects")
    for f in list(cache.iterdir()):
        f.unlink(missing_ok=True)
    four.finish(p)
    four.halt()
    refilled = len(s.transfers("upstream")) - before
    assert refilled > 0
    print(f"cache emptied during a read: the read finishes, {refilled} objects fetched again", flush=True)


def backing_faults(b):
    p = b.payload
    base, _ = b.template("template")
    layout = list(extents(base))
    marker = p.path.read_bytes()[5 * CHUNK:5 * CHUNK + 64]
    names = ["clone-a", "clone-b", "clone-bad"]
    for d in names:
        clone(base, b.tmp / d)
    damage(b.tmp / "clone-bad", marker)
    one, two, bad = [b.guest(d) for d in names]
    for g in (one, two, bad):
        g.boot()
    bad.refused(b.v1, "cannot be read here, which the store said")
    print("a damaged block: its reader ends at the fault", flush=True)
    one.cli("push", b.v2)
    digest = hashlib.sha256(b.v2.read_bytes()).hexdigest()
    assert "the start was refused" in one.cli("start", digest, "range", check=False).stderr
    print("the same bytes under their range ID: not in the backing, the start is refused", flush=True)
    secret = b.tmp / "secret"
    secret.write_text(secrets.token_hex(3 << 19))
    ident = one.cli("blob", "put", secret).stdout.strip()
    assert one.cli("blob", "read", ident, check=False).returncode == 0
    assert two.cli("blob", "read", ident, check=False).returncode != 0
    print("a put in one guest: the other has no such blob", flush=True)
    base.unlink()
    for g in (one, two):
        g.start(b.v1)
    for g in (one, two):
        g.finish(p)
    print("the backing deleted: two clones read all of it", flush=True)
    for g in (one, two, bad):
        g.halt()
    shared = allocated(one.disk, two.disk)
    apart = allocated(one.disk) + allocated(two.disk)
    assert apart - shared > p.size * .95, (apart, shared)
    kept = set(extents(two.disk))
    print(f"{len(kept & set(layout))} of the backing's {len(layout)} extents still whole in a clone", flush=True)


def main():
    cli = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    cli.add_argument("--host", required=True, help="Mac IPv4 address the guests can reach")
    cli.add_argument("--size", type=int, default=256, help="MiB of the generated payload")
    cli.add_argument("--payload", type=Path, help="an existing public file to read in its place")
    cli.add_argument("--only", nargs="+", default=["private", "cache", "backing"],
                     choices=["private", "cache", "backing"])
    cli.add_argument("--faults", action="store_true")
    cli.add_argument("--out", type=Path, help="write the counts as JSON")
    args = cli.parse_args()
    os.umask(0o077)
    size = args.payload.stat().st_size if args.payload else args.size << 20
    # With --faults, the cache, four guests and the backing.
    copies = 6 if args.faults else max({"private": 2, "cache": 3, "backing": 1}[k] for k in args.only)
    need = copies * size + (0 if args.payload else size) + (20 << 30)
    if shutil.disk_usage(BUILD).free < need:
        cli.error(f"needs {need >> 30} GiB free on this disk, 20 of them to spare")
    with tempfile.TemporaryDirectory(prefix="shared-", dir=BUILD) as temp:
        tmp = Path(temp)
        blob.profiles(tmp)
        payload = Payload(tmp, args.payload.resolve() if args.payload else generate(tmp / "payload", (args.size << 20) - 31))
        print(f"{payload.size} bytes, v1 {payload.v1}, v2 {payload.v2}", flush=True)
        binary = tmp / "origin"
        subprocess.run(["go", "test", "-c", "-o", binary, "."], cwd=ROOT / "tests/quic/peer", check=True)
        with blob.provider(tmp, args.host, "0", {}, []) as (port, _):
            b = Bench(tmp, args.host, port, binary, payload)
            try:
                if args.faults:
                    cache_faults(b)
                    backing_faults(b)
                    return
                results = {"bytes": payload.size, "load": os.getloadavg()[0]}
                for kind in args.only:
                    results[kind] = compare(b, kind)
                    show(kind, results[kind])
                if args.out:
                    args.out.write_text(json.dumps(results, indent=1) + "\n")
            finally:
                b.close()


if __name__ == "__main__":
    main()
