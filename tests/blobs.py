#!/usr/bin/env python3
"""Cut power on either side of a local seal and check independent wire fixtures."""
from contextlib import ExitStack
import hashlib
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
        f"console=hvc0 thp_anon=2M:always driver_async_probe=virtio-pci -- /tests/{program}.bin",
        "2048", "4", f"disk={disk}"
    ]
    if fork:
        command[3] = command[3].replace(" -- ", " fork=0 -- ")
    if peer:
        command[3] = ("console=hvc0 thp_anon=2M:always driver_async_probe=virtio-pci"
                      f" replicator=0 first=2 -- /apps/replicator.bin /tests/{program}.bin /apps/init.bin")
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
    for suffix in (".pid", ".console", ".sock", ".peer.sock", ".account", ".store.img"):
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
                   "_build/apps/gateway.bin", "_build/apps/replicator.bin", "_build/tests/journal.bin")
        garden("link", "-w", "3", *instances)
        for index, instance in enumerate(instances):
            log = garden("console", "-n", instance, "-l", "400")
            if ("journal: 2 entries" not in log or "the table of stores is full" in log
                    or "fault:" in log or private[:16] in log
                    or (index == 0 and f"store {owned[:16]} is a tree" not in log)):
                raise RuntimeError(log[-12000:])
        print("linked journals converged with 70 private blobs; owned tree discovered and private KV backup skipped")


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
                print("corrupt disk returned Integrity, owner served another pin")
        fork = Path(temp) / "fork.img"
        with fork.open("wb") as file:
            file.truncate(256 << 20)
        run_boot(fork, "locally sealed and reopened", False, "blobfork.g")
        run_boot(fork, "locally sealed and reopened", False, "blobfork.g", fork=True)
        run_boot(fork, "existing parent binding reopened", False, "blobfork.g")
        subprocess.run([BUILD / "storeverify", fork], check=True)
        print("fork resealed its inherited ID; original parent reopened after fork exit")
        duplicate = Path(temp) / "duplicate.img"
        with duplicate.open("wb") as file:
            file.truncate(1 << 30)
        run_boot(duplicate, "repeated 256 MiB seal reused its retained body", False, "blobduplicate.g")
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
        print("shared dirty-block quota refused append and index publication; owner recovered")
        journal_sync(duplicate, owned, private)
    assert observed.keys() == fixtures.keys()
    print("four descriptor fixtures match Python SHA-256 and the guest")


if __name__ == "__main__":
    main()
