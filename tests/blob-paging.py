#!/usr/bin/env python3
"""First-touch paging through init, sys.fs and the public HTTP/3 provider."""
import argparse
from contextlib import contextmanager
import hashlib
import importlib.util
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
CHUNK = 2 << 20


def module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


blob = module(ROOT / "tests/blob-transfer.py")
whole = module(ROOT / "tools/blobid.py")
ap = module(ROOT / "tools/sharing/test-ap.py")


def until(test, label, seconds=15):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if test():
            return
        time.sleep(.02)
    raise AssertionError(label)


def publish(public, seed):
    def put(body):
        digest = hashlib.sha256(body).digest()
        (public / blob.blob_key(digest)).write_bytes(body)
        return digest

    parts = [hashlib.shake_256(bytes([seed, i])).digest(n)
             for i, n in enumerate([CHUNK] * 4 + [97])]
    keys = list(map(put, parts))
    manifest = put(b"".join(keys))
    length = 4 * CHUNK + 97
    descriptor = put(b"GRDNBLB2" + struct.pack("<Q", length) + bytes(16) + manifest)
    return parts, list(map(blob.blob_key, keys)), blob.blob_key(manifest), blob.blob_key(descriptor)


def program(tree, out, name, ident, offsets, parts):
    lines = [f'const B str = blob "{ident}"', 'fn main = {',
             f'    print "{name} started " B.len "\\n"',
             f'    assert B.len == {4 * CHUNK + 97}']
    if CHUNK in offsets:
        lines.append(f'    let boundary = B[{CHUNK - 1}..{CHUNK + 1}]')
    for i, off in enumerate(offsets):
        load = f'boundary[{off - CHUNK + 1}]' if off in (CHUNK - 1, CHUNK) else f'B[{off}]'
        lines.extend([f'    let t{i} = monotime ()',
                      f'    let v{i} = {load}',
                      f'    let elapsed{i} = monotime () - t{i}',
                      f'    assert v{i} == {parts[off // CHUNK][off % CHUNK]}',
                      f'    print "{name} byte {off} " (int v{i}) " ns " elapsed{i} "\\n"'])
    lines.extend([f'    print "{name} complete\\n"', '}', ''])
    return compile_reader(tree, out, name, "\n".join(lines))


def compile_reader(tree, out, name, source_text):
    (tree / "reader.g").write_text(source_text)
    dest = out / name
    dest.mkdir()
    source = dest / "reader.c"
    with source.open("wb") as f:
        subprocess.run([BUILD / "lang", "build", tree, "reader.main"], stdout=f, check=True)
    subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", source, dest],
                   cwd=ROOT, check=True)
    return dest / "app.bin"


def check_session_stacks():
    # The Mac fixture runs the native provider. Include the browser reader
    # and the vault watcher in the compiler's account of the same service.
    report = subprocess.check_output([BUILD / "lang", "check", ROOT / "src", "sys.fs.main"], text=True)
    static = int(re.search(r"^stacks (\d+)$", report, re.M)[1])
    needs = re.findall(r"^suspends fn sys\.fs\.(\S+) need (\d+)$", report, re.M)
    roots = {name: int(need) for name, need in needs}
    service = static + roots["watch"] + roots["shared.worker"] + roots["web_read.serve"]
    for pagers in range(1, 9):
        total = service + pagers * roots["shared.pages"] + (8 - pagers) * roots["serve"]
        assert total <= 64, (pagers, total)


def exercise(host, tmp, public, publication, port, name):
    parts, keys, listing, ident = publish(public, 1)
    other, otherkeys, otherlisting, otherid = publish(public, 2)
    third, _, _, thirdid = publish(public, 3)
    assert parts[2][3] != other[2][3]
    tree = tmp / "src"
    tree.mkdir()
    shutil.copy(ROOT / "src/prelude.g", tree)
    (tree / "std").symlink_to(ROOT / "src/std")
    offsets = [7, CHUNK - 1, CHUNK, 4 * CHUNK + 96]
    readers = {}
    readers["slowmeta"] = program(tree, tmp, "slowmeta", thirdid, [], third)
    # These v1 IDs bracket the range ID in the compiler's sorted asset table.
    remote = hashlib.sha256((public / ident).read_bytes()).digest()
    local = ["local4", "local0"]
    assert whole.blob_id(local[0].encode()) < remote < whole.blob_id(local[1].encode())
    for s in local:
        localid = whole.base58(whole.blob_id(s.encode()))
        readers[s] = compile_reader(tree, tmp, s, f'''const A str = blob "{localid}"
const B str = blob "{ident}"
fn main = {{
    let expected = "{s}"
    assert A.len == expected.len
    for i in 0..A.len {{ assert A[i] == expected[i] }}
    assert int B[7] == {parts[0][7]}
    print "{s} mixed complete\\n"
}}
''')
    for prog, indexes in [("edges", offsets), ("together", [2 * CHUNK + 3]),
                          ("cachedread", [CHUNK]), ("missing", [3 * CHUNK + 5])]:
        readers[prog] = program(tree, tmp, prog, ident, indexes, parts)
    for prog, indexes in [("length", []), ("replacement", [2 * CHUNK + 3]),
                          ("late", [3 * CHUNK + 8]), ("tail", [4 * CHUNK])]:
        readers[prog] = program(tree, tmp, prog, otherid, indexes, other)
    readers["lease"] = compile_reader(tree, tmp, "lease", f'''const B str = blob "{ident}"
fn main = {{
    print "lease ready " B.len "\\n"
    select {{ until (monotime () + 120sec) => {{ }} }}
}}
''')

    # Two different misses race for one free worker queue entry. Each child
    # moves its sole sender so an admission fault wakes its own watcher.
    readers["family"] = compile_reader(tree, tmp, "family", f'''const B str = blob "{otherid}"
fn child off int, expected int, answer wchan bool = {{
    assert int B[off] == expected
    try send answer true
}}
fn watch result rchan bool, done wchan bool -> int = {{
    let ok = if let v = recv result then v else false
    try send done ok
    0
}}
fn main = {{
    let a, ar = channel bool
    let b, br = channel bool
    let done, rx = channel bool 2
    let wa = spawn coro watch ar (clone done)
    let wb = spawn coro watch br done
    let _ = try spawn cell child 0 {other[0][0]} a
    let _ = try spawn cell child {CHUNK} {other[1][0]} b
    assert !(try recv rx)
    assert int B[{2 * CHUNK + 3}] == {other[2][3]}
    print "family cached at capacity\\n"
    assert try recv rx
    let _ = await wa
    let _ = await wb
    print "family complete\\n"
}}
''')
    observed = tmp / "read-log"
    observed.touch()
    arrivals = tmp / "read-starts"
    arrivals.touch()
    raw_id = hashlib.sha256((public / ident).read_bytes()).hexdigest()
    failing = f"remote blob {raw_id} offset {3 * CHUNK + 5}"
    console = BUILD / (name + ".console")
    def cli(op, *args):
        return ap.pong.garden(op, name, *map(str, args)).stdout

    def start(prog, label):
        binary = readers[prog]
        cli("push", binary)
        result = cli("start", hashlib.sha256(binary.read_bytes()).hexdigest(), label)
        return int(re.search(r"cell (\d+) runs ", result)[1])

    def traffic(want):
        expected = [f"GET /objects/{key} {(public / key).stat().st_size}" for key in want]
        until(lambda: len(observed.read_text().splitlines()) >= len(want), expected)
        lines = observed.read_text().splitlines()
        assert lines == expected, (lines, expected)
        observed.write_text("")
        print("origin:", expected, flush=True)

    def wait(marker, count=1):
        ap.wait_log(name, marker.encode(), count=count)

    @contextmanager
    def garden(online):
        roles = ["offscreen=1", "service=0", "buildport=0", "gateway=0", "source=1", "fs=2"]
        bins = ["gateway.g.bin", "source.bin", "fs.g.bin"]
        if online:
            roles += ["quic=3", "gardenap=4", "vault=5", "apsetup=1",
                      "mac=" + ap.guest_mac("pager" + name)]
            bins += ["quicprovider.g.bin", "gardenap.g.bin", "vault.g.bin"]
        live = []
        try:
            ap.boot_guest(live, name, *roles, *["_build/apps/" + b for b in bins])
            if online:
                marker = b"Garden AP profile unlocked"
                before = ap.count_log(name, marker)
                subprocess.run(["node", ROOT / "host/macos/profile.mjs", BUILD / (name + ".sock"),
                                host, port, "garden.test", tmp / "tls.crt", tmp / "reader.unlock"],
                               check=True, timeout=25, env={**os.environ,
                               "GARDEN_BLOB_READ_BASE": publication["GARDEN_TEST_READ_BASE"]})
                ap.wait_log(name, marker, count=before + 1)
            yield
        finally:
            ap.halt_guests(live)

    def hold(key):
        (tmp / "held-body").unlink(missing_ok=True)
        (tmp / "hold-body").write_text(key)

    def held(key):
        until(lambda: (tmp / "held-body").exists() and (tmp / "held-body").read_text() == key, key)

    def release():
        (tmp / "hold-body").unlink()

    def parked(slot, label):
        until(lambda: f"cell {slot}: {label}, waiting," in cli("cells"), (slot, label))

    def ping():
        before = ap.count_log(name, b"ping: ok")
        r = cli("load", "-w", "5", BUILD / "tests/ping.g.bin")
        assert "exited with 0" in r, r
        wait("ping: ok", before + 1)

    with garden(True):
        hold(listing)
        start("edges", "first")
        wait(f"edges started {4 * CHUNK + 97}")
        held(listing)
        assert arrivals.read_text().splitlines() == [f"/objects/{ident}", f"/objects/{listing}"]
        traffic([ident])
        print("started and authenticated length before any payload GET", flush=True)
        release()
        wait("edges complete")
        traffic([listing, keys[0], keys[1], keys[4]])
        start("length", "length")
        wait("length complete")
        traffic([otherid])
        hold(keys[2])
        first = start("together", "cancel")
        held(keys[2])
        survivor = start("together", "survivor")
        parked(first, "cancel")
        wait("together started", 2)
        parked(survivor, "survivor")
        start("cachedread", "resident")
        wait("cachedread complete")
        ping()
        cli("stop", "-w", "5", first)
        replacement = start("replacement", "different")
        assert replacement == first, (first, replacement)
        parked(replacement, "different")
        assert arrivals.read_text().splitlines().count(f"/objects/{keys[2]}") == 1
        assert (tmp / "hold-done").read_text() != keys[2]
        print(f"held chunk 2; both readers parked; cached reader finished; ping replied; stopped {first}; "
              f"replacement in {replacement} parked on a different ID; releasing", flush=True)
        release()
        wait("together complete")
        wait("replacement complete")
        traffic([keys[2], otherlisting, otherkeys[2]])
        assert console.read_text().count("together complete") == 1
        for line in console.read_text().splitlines():
            if "edges byte" in line:
                print("online", line)
        # The second waiter reaches its deadline after the first one. Resume
        # the paused reader only after the worker has sent its late answer.
        hold(otherkeys[3])
        paused = start("late", "paused")
        held(otherkeys[3])
        parked(paused, "paused")
        cli("pause", paused)
        expired = start("late", "deadline")
        parked(expired, "deadline")
        ap.wait_log(name, f"bedrock: cell {expired}: fault: data abort".encode(), seconds=45)
        assert (tmp / "hold-done").read_text() != otherkeys[3]
        release()
        start("late", "healthy")
        wait("late complete")
        cli("resume", paused)
        wait(f"bedrock: cell {paused}: fault: data abort")
        otherhex = hashlib.sha256((public / otherid).read_bytes()).hexdigest()
        wait(f"remote blob {otherhex} offset {3 * CHUNK + 8} Unavailable", 2)
        assert console.read_text().count("late complete") == 1
        traffic([otherkeys[3]])
        hold(otherkeys[4])
        start("tail", "heldtail")
        held(otherkeys[4])
        start("family", "siblings")
        wait("family cached at capacity")
        assert (tmp / "hold-done").read_text() != otherkeys[4]
        assert any(f"remote blob {otherhex} offset {off} Full" in console.read_text()
                   for off in [0, CHUNK])
        release()
        wait("family complete")
        wait("tail complete")
        queued = 1 if f"remote blob {otherhex} offset 0 Full" in console.read_text() else 0
        traffic([otherkeys[4], otherkeys[queued]])
    with garden(False):
        before = ap.count_log(name, b"edges complete")
        start("edges", "cached")
        wait("edges complete", before + 1)
        slot = start("missing", "offline")
        wait(f"{failing} Unavailable")
        wait(f"bedrock: cell {slot}: fault: data abort")
        assert "missing complete" not in console.read_text()
        ping()
        traffic([])
        for line in console.read_text().splitlines():
            if "edges byte" in line:
                print("cached", line)
        # With six pagers plus source, each mixed reader can take the last
        # lease. Its local grant must succeed in either asset table order.
        leased = []
        for i in range(6):
            leased.append(start("lease", f"lease{i}"))
            wait(f"lease ready {4 * CHUNK + 97}", i + 1)
        for s in local:
            path = tmp / (s + ".txt")
            path.write_text(s)
            assert cli("blob", "put", path).strip() == whole.base58(whole.blob_id(s.encode()))
            assert "exited with 0" in cli("load", "-w", "5", readers[s])
            wait(f"{s} mixed complete")
        print("source and six pagers; mixed local and remote reads finished in both ID orders")
        leased.append(start("lease", "lease6"))
        wait(f"lease ready {4 * CHUNK + 97}", 7)
        digest = hashlib.sha256(readers["lease"].read_bytes()).hexdigest()
        full = ap.pong.garden("start", name, digest, "overlimit", check=False)
        assert full.returncode and "the start was refused" in full.stderr, (full.stdout, full.stderr)
        cli("stop", "-w", "5", leased[0])
        start("lease", "readmitted")
        wait(f"lease ready {4 * CHUNK + 97}", 8)
        traffic([])
        print("source and seven pagers admitted; eighth pager refused; released lease reused")
    with garden(True):
        path = public / keys[3]
        path.write_bytes(bytes(CHUNK))
        count = ap.count_log(name, b"lease ready")
        idle = []
        for i in range(6):
            idle.append(start("lease", f"idle{i}"))
            wait(f"lease ready {4 * CHUNK + 97}", count + i + 1)
        hold(thirdid)
        cli("push", readers["slowmeta"])
        digest = hashlib.sha256(readers["slowmeta"].read_bytes()).hexdigest()
        timedout = ap.pong.garden("start", name, digest, "slowmeta", check=False)
        assert timedout.returncode and "the start was refused" in timedout.stderr, timedout
        held(thirdid)
        assert "slowmeta started" not in console.read_text()
        assert "exited with 0" in cli("load", "-w", "5", readers["cachedread"])
        assert (tmp / "hold-done").read_text() != thirdid
        print("cold descriptor held; launch expired; cached range started, read and exited; releasing")
        release()
        traffic([thirdid])
        assert "exited with 0" in cli("start", "-w", "5", digest, "retry")
        wait("slowmeta complete")
        traffic([])
        for slot in idle[2:]:
            cli("stop", "-w", "5", slot)
        hold(keys[3])
        accepted = [start("missing", "bad0")]
        held(keys[3])
        for i in range(1, 4):
            accepted.append(start("missing", f"bad{i}"))
        for i, slot in enumerate(accepted):
            parked(slot, f"bad{i}")
        start("missing", "overflow")
        wait(f"{failing} Full")
        ping()
        release()
        wait(f"{failing} Damaged", len(accepted))
        for slot in accepted:
            wait(f"bedrock: cell {slot}: fault: data abort")
        assert "missing complete" not in console.read_text()
        traffic([keys[3]])
        ping()
    # The worker granted a cache Space before Bedrock checked the stored block.
    # Alter just this known payload on the stopped fixture's disposable disk.
    marker = parts[0][:64]
    with (tmp / "disk").open("r+b") as disk, mmap.mmap(disk.fileno(), 0) as image:
        pos = image.find(marker)
        assert pos >= 0
        while pos >= 0:
            image[pos] ^= 1
            pos = image.find(marker, pos + len(marker))
    with garden(False):
        count = ap.count_log(name, f"{failing} Unavailable".encode())
        slot = start("missing", "unverified")
        wait(f"{failing} Unavailable", count + 1)
        wait(f"bedrock: cell {slot}: fault: data abort")
        assert "missing complete" not in console.read_text()
        damaged = start("edges", "diskfault")
        wait(f"remote blob {raw_id} offset 7 Damaged")
        wait(f"bedrock: cell {damaged}: fault: data abort")
        assert "edges byte 7 " not in console.read_text()
        ping()
        traffic([])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    args = parser.parse_args()
    check_session_stacks()
    os.umask(0o077)
    name = "pg" + secrets.token_hex(4)
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        tmp = Path(temp)
        disk = BUILD / (name + ".store.img")
        with (tmp / "disk").open("wb") as f:
            f.truncate(1 << 30)
        disk.symlink_to(tmp / "disk")
        try:
            blob.profiles(tmp)
            origin = tmp / "origin"
            subprocess.run(["go", "test", "-c", "-o", origin, "."], cwd=ROOT / "tests/quic/peer", check=True)
            with blob.origin(tmp, args.host, peer=[origin, "-test.run=^TestResourceOrigin$"]) as pub:
                with blob.provider(tmp, args.host, "0", pub, []) as (port, _):
                    exercise(args.host, tmp, Path(pub["GARDEN_TEST_PUBLIC_DIR"]), pub, port, name)
        finally:
            disk.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
