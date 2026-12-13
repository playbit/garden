#!/usr/bin/env python3
"""Cut power on either side of a local seal and check independent wire fixtures."""
from contextlib import ExitStack
import argparse
import hashlib
import importlib.util
import json
import mmap
import os
from pathlib import Path
import re
import selectors
import shutil
import signal
import struct
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FIXTURE = Path(__file__).with_name("blob-v1.json")


def run_boot(disk, marker, cut, program="blobs.g", peer=None, fork=False):
    command = [
        BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
        f"console=hvc0 driver_async_probe=virtio-pci -- /tests/{program}.bin",
        "2048", "4", f"disk={disk}"
    ]
    if fork:
        command[3] = command[3].replace(" -- ", " fork=0 -- ")
    if peer:
        command[3] = ("console=hvc0 driver_async_probe=virtio-pci"
                      f" replicator=0 first=2 -- /apps/replicator.g.bin /tests/{program}.bin /apps/init.bin")
        command.append(f"peer={peer}")
    log = bytearray()
    deadline = time.monotonic() + 180
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as vm:
        try:
            with selectors.DefaultSelector() as ready:
                ready.register(vm.stdout, selectors.EVENT_READ)
                while ready.select(max(0, deadline - time.monotonic())):
                    chunk = os.read(vm.stdout.fileno(), 8192)
                    if not chunk:
                        break
                    log.extend(chunk)
                    if cut and marker.encode() in log:
                        vm.kill()
                        assert vm.wait(timeout=10) == -signal.SIGKILL
                        break
                else:
                    raise TimeoutError(marker)
            if marker.encode() not in log or (not cut and
                    (vm.wait(timeout=10) != 0 or b"cell 0: exit 0:" not in log)):
                raise RuntimeError(log[-5000:].decode(errors="replace"))
        finally:
            if vm.poll() is None:
                vm.kill()
    return log.decode(errors="replace")


def garden(*args):
    return subprocess.run([BUILD / "garden", *args], cwd=ROOT, capture_output=True,
                          text=True, check=True, timeout=90).stdout


def stop_peer(instance):
    garden("halt", "-n", instance)
    try:
        stopped(BUILD / (instance + ".store.img"))
    finally:
        for suffix in (".pid", ".console", ".sock", ".peer.sock", ".store.img"):
            (BUILD / (instance + suffix)).unlink(missing_ok=True)


def journal_sync(disk, owned, private):
    with ExitStack() as cleanup:
        instances = []
        for source in (disk, None):
            with tempfile.NamedTemporaryFile(dir=BUILD, prefix="blob", suffix=".store.img",
                                             delete=False) as store:
                store.truncate(1 << 30)
                instance = Path(store.name).name.removesuffix(".store.img")
            if source:
                # Move the disposable disk so the named sender sees
                # the same children on first discovery, before its journal.
                os.replace(source, store.name)
            instances.append(instance)
            cleanup.callback(stop_peer, instance)
            garden("boot", "-n", instance, "offscreen=1", "service=0", "gateway=0", "replicator=1",
                   "_build/apps/gateway.g.bin", "_build/apps/replicator.g.bin", "_build/tests/journal.bin")
        garden("link", "-w", "3", *instances)
        for index, instance in enumerate(instances):
            log = garden("console", "-n", instance, "-l", "400")
            if ("journal: 2 entries" not in log or "the table of stores is full" in log
                    or "fault:" in log or private[:16] in log
                    or (index == 0 and f"store {owned[:16]} is a tree" not in log)):
                raise RuntimeError(log[-12000:])
        print("linked journals converged with 70 private blobs; owned tree discovered and private KV backup skipped")


def filesystem_boot():
    spec = importlib.util.spec_from_file_location("fs_local", ROOT / "tests/fs-local.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.boot


def expected_files(sizes):
    # A page's offset occupies the low eight bytes, including above 4 GiB.
    page = bytes(i % 251 for i in range(4096))
    window = bytearray(page * 512)
    hashes = {}
    digest = hashlib.sha256()
    for offset in range(0, max(sizes), len(window)):
        for i in range(0, len(window), len(page)):
            struct.pack_into("<Q", window, i, offset + i)
        digest.update(window)
        end = offset + len(window)
        if end in sizes:
            hashes[sizes[end]] = (end, digest.hexdigest())
    return hashes


def stopped(disk):
    out = subprocess.check_output([BUILD / "storeverify", disk], text=True)
    print(out.rstrip(), flush=True)
    return int(re.search(r"(\d+) pages free", out)[1])


def extent_recovery(temp):
    boot = filesystem_boot()
    seed = temp / "extent-seed.img"
    with seed.open("wb") as f:
        f.truncate(256 << 20)
    assert "seeded original revision" in boot(seed, "fsids=13000-13000", program="fs_extent_seed")
    assert "prior revision visible" in boot(seed, "", program="fs_extents")
    stopped(seed)
    for name, program, marker, service in (
        ("before", "fs_checkpoint", "replacement checkpointed before close", "/apps/fs.g.bin"),
        ("after", "fs_replace", "durable replacement before reply", "/tests/fs_reply_cut.g.bin"),
        ("live", "fs_replace", None, "/apps/fs.g.bin"),
        ("full", "fs_extent_full", None, "/apps/fs.g.bin"),
    ):
        disk = temp / f"extent-{name}.img"
        shutil.copyfile(seed, disk)
        log = boot(disk, "fsids=13001-13001", program=program, service=service, cut=marker)
        if name == "live":
            assert "pinned old reader and repeated close verified" in log, log[-6000:]
        if name == "full":
            assert "failed replacement preserved old bytes" in log, log[-6000:]
        cut_free = stopped(disk)
        if name == "before":
            # Damage only the unsealed manifest on an otherwise identical
            # stopped disk. Reclamation needs its ownership, never its bytes.
            damaged_draft = temp / "damaged-draft.img"
            shutil.copyfile(disk, damaged_draft)
            with damaged_draft.open("r+b") as f, mmap.mmap(f.fileno(), 0) as data:
                needle = b"GRDNEXT1" + bytes(8 + 64)
                pos = data.find(needle)
                changed = 0
                while pos >= 0:
                    if pos % 4096 == 0 and any(data[pos + 80:pos + 96]):
                        data[pos] ^= 1
                        changed += 1
                    pos = data.find(needle, pos + 1)
                assert changed
            assert subprocess.run([BUILD / "storeverify", damaged_draft], capture_output=True).returncode != 0
            recovered = boot(damaged_draft, "", program="fs_extents")
            assert "prior revision visible" in recovered, recovered[-6000:]
            assert stopped(damaged_draft) - cut_free >= (32 << 20) // 4096
        reopened = boot(disk, "", program="fs_extents")
        expected = "new replacement visible" if name in ("after", "live") else "prior revision visible"
        assert expected in reopened, reopened[-6000:]
        free = stopped(disk)
        if name == "before":
            # Three completed 16 MiB extents at the cut. Allow for the
            # incremental deletion walk and metadata on the recovered boot.
            assert free - cut_free >= (32 << 20) // 4096, (cut_free, free)
            print(f"recovery returned {(free - cut_free) * 4096} bytes after the checkpoint cut")
        if name == "after":
            # Corrupt a page in the second committed extent on a copy.
            # The fs must survive the integrity error and serve the old pin.
            damaged = temp / "extent-damage.img"
            shutil.copyfile(disk, damaged)
            page = bytearray((i + 29) % 251 for i in range(4096))
            struct.pack_into("<Q", page, 0, (16 << 20) + 4096 + 29)
            with damaged.open("r+b") as f, mmap.mmap(f.fileno(), 0) as data:
                pos = data.find(page)
                assert pos >= 0 and data.find(page, pos + 1) == -1
                data[pos + 8] ^= 1
            broken = boot(damaged, "", program="fs_extent_damage")
            assert "damaged extent rejected and historical pin intact" in broken and "fails its hash" in broken
            # The reader that mapped the damaged body ended at its first read of the block.
            assert len(re.findall(r"ended at a load from 0x[0-9a-f]+: block 0 of space [0-9a-f]+ cannot be read here", broken)) == 1, broken[-6000:]
            assert subprocess.run([BUILD / "storeverify", damaged], capture_output=True).returncode != 0
        print(f"extent replacement {name}: {expected}", flush=True)


def large_files(growth=False):
    start = time.monotonic()
    boot = filesystem_boot()
    sizes = {257 << 30: "capacity"} if growth else {3 << 30: "three", 20 << 30: "twenty"}
    expected = expected_files(sizes)
    disk_gib = 272 if growth else 32
    program = "fs_object_growth" if growth else "fs_large"
    with tempfile.TemporaryDirectory(dir=BUILD) as path:
        image = Path(path) / "large.img"
        with image.open("wb") as f:
            f.truncate(disk_gib << 30)
        sealed = {}
        for grant in ("fsids=12000-12001", ""):
            log = boot(image, grant, program=program, timeout=14400 if growth else 3600)
            print("\n".join(line for line in log.splitlines() if line.startswith("fs: ")), flush=True)
            if not grant:
                compared = list(map(int, re.findall(r"fs: compared (\d+) returned bytes", log)))
                assert compared == list(sizes), log[-6000:]
            if grant:
                dirty = max(map(int, re.findall(r"bedrock: commit \d+: (\d+) blocks", log)))
                assert dirty <= 9, dirty
                print(f"peak checkpoint: {dirty} dirty 2 MiB blocks", flush=True)
                pool = re.search(r"bedrock: pool: writes not yet committed: ([^;]+)", log)
                assert pool
                print(pool[0], flush=True)
            identifiers = dict(re.findall(r"fs: blob (\w+) ([0-9a-f]{64})", log))
            assert identifiers.keys() == expected.keys()
            if grant:
                sealed = identifiers
            else:
                assert identifiers == sealed
            actual = {name: (int(size), digest) for name, size, digest in
                      re.findall(r"fs: digest (\w+) (\d+) ([0-9a-f]{64})", log)}
            assert actual == expected and "large files verified" in log, log[-6000:]
            subprocess.run([BUILD / "storeverify", image], check=True)
    print(f"{disk_gib} GiB disk, two boots and both stopped-disk verifications in {time.monotonic() - start:.1f}s")


def main():
    fixtures = json.loads(FIXTURE.read_text())
    large_size = (2 << 20) + 17
    bodies = {"empty": b"", "small": b"abc", "later": b"abc",
              "large": (bytes(range(251)) * ((large_size + 250) // 251))[:large_size]}
    for name, item in fixtures.items():
        body = bodies[name]
        assert len(body) == item["length"]
        payload = hashlib.sha256(body).digest()
        encoded = struct.pack("<8sQqq32s", b"GRDNBLB1", len(body), item["created_ns"],
                              item["modified_ns"], payload)
        assert payload.hex() == item["payload_sha256"]
        assert encoded.hex() == item["descriptor"]
        assert hashlib.sha256(encoded).hexdigest() == item["id"]
    observed = {}
    refused = None
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        extent_recovery(Path(temp))
        recovery = Path(temp) / "blobrecovery.img"
        with recovery.open("wb") as f:
            f.truncate(256 << 20)
        for marker in ("abandoned checkpoint ready", "recovery retried after window pressure"):
            run_boot(recovery, marker, False, "blobrecovery")
            stopped(recovery)
            print(marker, flush=True)
        disk = Path(temp) / "store.img"
        with disk.open("wb") as f:
            f.truncate(256 << 20)
        for marker, cut in [("staged before seal", True), ("durable after seal", True),
                            ("all local cases passed", False),
                            ("reopened large and refused seal absent", False)]:
            log = run_boot(disk, marker, cut)
            for name, desc, identifier in re.findall(r"fixture (\w+) ([0-9a-f]{128}) ([0-9a-f]{64})", log):
                assert (desc, identifier) == (fixtures[name]["descriptor"], fixtures[name]["id"])
                observed[name] = identifier
            if marker == "all local cases passed":
                full = re.search(r"storage full on (grow|seal) after (\d+) bodies", log)
                assert full
                refused = full.group(2)
                print(full.group())
            elif marker.startswith("reopened"):
                assert refused and f"{marker} at {refused}" in log
                assert "multi-block map complete" in log
            print(marker, flush=True)
            subprocess.run([BUILD / "storeverify", disk], check=True)
            if marker == "durable after seal":
                # Damage the retained payload in a disposable disk copy, below
                # the block hashes. Eager snapshot verification must return an
                # error and let the cell continue to serve the empty revision.
                damaged = Path(temp) / "damaged.img"
                shutil.copyfile(disk, damaged)
                record = bytes.fromhex(fixtures["small"]["descriptor"]) + b"abc"
                with damaged.open("r+b") as file, mmap.mmap(file.fileno(), 0) as data:
                    pos = data.find(record)
                    assert pos >= 0 and data.find(record, pos + 1) < 0
                    data[pos + len(record) - 1] ^= 1
                log = run_boot(damaged, "rejected damaged disk, earlier pin intact", False)
                assert "fails its hash" in log
                assert subprocess.run([BUILD / "storeverify", damaged], capture_output=True).returncode != 0
                print("corrupt disk returned Integrity, owner served another pin")
        fork = Path(temp) / "fork.img"
        with fork.open("wb") as file:
            file.truncate(256 << 20)
        run_boot(fork, "locally sealed and reopened", False, "blob_fork.g")
        run_boot(fork, "locally sealed and reopened", False, "blob_fork.g", fork=True)
        run_boot(fork, "existing parent binding reopened", False, "blob_fork.g")
        subprocess.run([BUILD / "storeverify", fork], check=True)
        print("fork resealed its inherited ID; original parent reopened after fork exit")
        duplicate = Path(temp) / "duplicate.img"
        with duplicate.open("wb") as file:
            file.truncate(1 << 30)
        run_boot(duplicate, "repeated 256 MiB seal reused its retained body", False, "blob_duplicate.g")
        subprocess.run([BUILD / "storeverify", duplicate], check=True)
        print("repeated 256 MiB seal")
        log = run_boot(duplicate, "owned tree ", False, "blobdiscovery")
        private = re.search(r"private child ([0-9a-f]{32})", log).group(1)
        owned = re.search(r"owned tree ([0-9a-f]{32})", log).group(1)
        changing = re.search(r"mutable child ([0-9a-f]{32})", log).group(1)
        run_boot(duplicate, f"store {changing[:16]} is a tree now", True, "blobdiscovery",
                 Path(temp) / "retype.peer")
        print("ordinary raw child became a tree under its original watch")
        quota = Path(temp) / "quota.img"
        with quota.open("wb") as file:
            file.truncate(1 << 30)
        run_boot(quota, "dirty quota refused append and seal, owner recovered", False, "blobquota")
        stopped(quota)
        print("shared dirty-block quota refused append and index publication; owner recovered")
        journal_sync(duplicate, owned, private)
    assert observed.keys() == fixtures.keys()
    print("four descriptor fixtures match Python SHA-256 and the guest")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--large", action="store_true", help="stream 3 and 20 GiB through the G filesystem client")
    parser.add_argument("--object-growth", action="store_true", help="write and reopen one dense 257 GiB file")
    args = parser.parse_args()
    if args.large or args.object_growth:
        large_files(args.object_growth)
    else:
        main()
