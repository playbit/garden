#!/usr/bin/env python3
"""Filesystem step 6. Resume an upload, reopen its receipt and fetch from a fresh signed-out Garden."""
import argparse
from contextlib import contextmanager, ExitStack
import hashlib
import json
import os
import re
import shutil
import struct
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
# Nanoseconds since the epoch, also supplied by tests/blob/clock.c.
MODEL_TIME = 1796081973493784113


@contextmanager
def process(args, **kwargs):
    with subprocess.Popen(args, **kwargs) as proc:
        try:
            yield proc
        finally:
            proc.kill()
            if proc.returncode is None:
                _, status, usage = os.wait4(proc.pid, 0)
                proc.returncode = os.waitstatus_to_exitcode(status)
                print(f"{Path(args[0]).name} peak RSS {usage.ru_maxrss} bytes", flush=True)


def wait_for(marker, log, proc, count=1, timeout=60):
    deadline = time.monotonic() + timeout
    pattern = marker.encode()
    matches = 0
    pending = b""
    with log.open("rb") as source:
        while time.monotonic() < deadline and proc.poll() is None:
            chunk = source.read(65536)
            if not chunk:
                time.sleep(0.1)
                continue
            data = pending + chunk
            parts = data.split(pattern)
            matches += len(parts) - 1
            if matches >= count:
                print(f"{time.strftime('%H:%M:%S')} {marker}", flush=True)
                return
            pending = parts[-1][-max(len(pattern), 16):]
            if (b": fault:" in data or b"panicked:" in data or
                    marker.startswith("retained acknowledgment") and b"upload remains pending" in data):
                break
        source.seek(max(0, log.stat().st_size - 8000))
        raise RuntimeError(f"expected {marker}\n{source.read().decode(errors='replace')}")


def tensor_header(size):
    body = size - 256
    fields = {"weights": {"dtype": "U8", "shape": [body], "data_offsets": [0, body]}}
    return struct.pack("<Q", 248) + json.dumps(fields, separators=(",", ":")).encode().ljust(248, b" ")


def tensor_digest(size, header):
    window = 2 << 20
    block = bytearray((bytes(range(1, 252)) * (window // 251 + 1))[:window])
    prefix = block[:256]
    block[:256] = header
    h = hashlib.sha256()
    for pos in range(0, size, window):
        if pos:
            struct.pack_into("<Q", block, 0, pos)
        h.update(memoryview(block)[:min(size - pos, window)])
        if not pos:
            block[:256] = prefix
    return h.digest()


def profiles(private):
    objects = private / "objects"
    objects.mkdir()
    for actor in ("alice", "bob"):
        for suffix in ("id", "seed"):
            (private / f"{actor}.{suffix}").write_text(secrets.token_hex(16))
    (private / "reader.unlock").write_bytes(secrets.token_bytes(32))
    subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                    "-nodes", "-days", "30", "-subj", "/CN=garden.test",
                    "-addext", "subjectAltName=DNS:garden.test", "-out", private / "tls.crt",
                    "-keyout", private / "tls.key"], check=True)


@contextmanager
def provider(private, host, port, damaged=False, cut=False):
    env = {**os.environ, "GARDEN_TEST_PROFILES": str(private),
           "GARDEN_TEST_LISTEN": f"{host}:{port}", "GARDEN_TEST_BLOBS": str(private / "objects")}
    if cut:
        env["GARDEN_TEST_CUT_GET"] = "1"
    if damaged:
        env["GARDEN_TEST_DAMAGED_READS"] = "1"
    fixture = os.environ.get("GARDEN_AP_FIXTURE")
    if not fixture:
        raise SystemExit("Set GARDEN_AP_FIXTURE to the AP test peer (see ap/guest.md).")
    with process([fixture, "-test.run=^TestGardenProfiles$"],
                 env=env, stdout=subprocess.PIPE, text=True) as proc:
        line = proc.stdout.readline().strip()
        if not line.startswith(host + ":"):
            raise RuntimeError(f"provider failed to start: {line}")
        print(f"Blob provider listening on {line}, storing files in {private / 'objects'}", flush=True)
        yield line.rsplit(":", 1)[1]


def acceptance(private, host, size=0):
    fixture = json.loads((ROOT / "tests/blob-v1.json").read_text())["large"]
    blob_id = bytes.fromhex(fixture["id"])
    timeout = max(90, size // (64 << 10))
    cut = (4 << 30 if size > (4 << 30) + 65536 else 0) + 65536
    objects = private / "objects"
    profiles(private)

    @contextmanager
    def garden(actor, port, enroll=False):
        disk = private / (actor + ".img")
        if not disk.exists():
            with disk.open("xb") as f:
                f.truncate(max(1 << 30, size + size // 4 + (1 << 30)))
        endpoint = private / (actor + ".account")
        endpoint.unlink(missing_ok=True)
        # profile.mjs finds the vault's socket beside the account's, by its suffix.
        unlock = private / (actor + ".vault")
        unlock.unlink(missing_ok=True)
        log = private / (actor + ".console")
        mac = bytearray(hashlib.sha256(f"blob test {private} {actor}".encode()).digest()[:6])
        mac[0] = (mac[0] & 0xfc) | 2
        words = ("console=hvc0 driver_async_probe=virtio-pci first=5 "
                 "gateway=0 source=1 quic=2 quic_client=3 peer=3 vault=4 prog0=/tests/blobworker.g.bin "
                 "-- /apps/gateway.bin /apps/source.bin /apps/quic.bin /tests/blobtransfer.g.bin "
                 "/apps/vault.g.bin /apps/init.bin")
        with ExitStack() as stack:
            # VZ releases a killed VM's disk attachment asynchronously.
            for attempt in range(12):
                out = stack.enter_context(log.open("wb"))
                vm = stack.enter_context(process(
                    [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", words, "2048", "4",
                     f"disk={disk}", "network=1", "mac=" + mac.hex(":"), "agent=" + str(private / "agent"),
                     "peer=" + str(private / "peer"), f"account={endpoint}", f"vault={unlock}"],
                    stdout=out, stderr=out))
                try:
                    wait_for("is the source cell", log, vm)
                    break
                except RuntimeError:
                    if attempt == 11 or "storage device attachment is invalid" not in log.read_text(errors="replace"):
                        raise
                    stack.close()
                    time.sleep(0.5)
            args = ["node", ROOT / "host/macos/profile.mjs", endpoint, host, port, "garden.test",
                    private / "tls.crt", private / (actor + ".unlock")]
            if enroll:
                # The vault takes the account key. The upload's proof is the vault's signature.
                args += [(private / "alice.id").read_text(), private / "alice.seed", "alice@example.invalid"]
            subprocess.run(args, check=True, timeout=25)
            wait_for("blob profile enrolled=" + ("1" if actor == "alice" else "0"), log, vm)

            def command(op, identifier=None):
                with socket.socket(socket.AF_UNIX) as sock:
                    sock.connect(str(endpoint))
                    body = bytes([op]) + (blob_id if identifier is None else identifier)
                    sock.sendall(len(body).to_bytes(2, "big") + body)
            yield command, lambda marker, count=1: wait_for(marker, log, vm, count, timeout)
            if size:
                # VZ runs the guest in an XPC service that owns the block device.
                pid = subprocess.check_output(
                    ["lsof", "-nP", "-t", "-a", "-c", "com.apple.Virt", "--", disk], text=True
                ).strip()
                peak = subprocess.check_output([private / "vm-footprint", pid], text=True).strip()
                print(f"{actor} VM peak physical footprint {peak} bytes", flush=True)

    retained = objects / blob_id.hex()
    with provider(private, host, "0") as port:
        with garden("alice", port, enroll=True) as (command, wait):
            if size:
                header = tensor_header(size)
                command(7, struct.pack("<Q", size) + header)
                digest = tensor_digest(size, header)
                wait("model sealed ")
                console = private / "alice.console"
                for _ in range(100):
                    match = re.search(rb"model sealed ([0-9a-f]{128}) ([0-9a-f]{64})", console.read_bytes())
                    if match:
                        break
                    time.sleep(0.1)
                assert match
                descriptor = bytes.fromhex(match[1].decode())
                expected = b"GRDNBLB1" + struct.pack("<Qqq", size, MODEL_TIME, MODEL_TIME) + digest
                assert expected == descriptor
                blob_id = hashlib.sha256(expected).digest()
                assert blob_id.hex().encode() == match[2]
                retained = objects / blob_id.hex()
                print(f"sealed {size} bytes, SHA-256 {digest.hex()}, Blob ID {blob_id.hex()}", flush=True)
                command(8)
            else:
                command(1)
            wait(f"upload prefix sent {cut}")
            partial = objects / ("partial-" + (private / "alice.id").read_text())
            until = time.monotonic() + 60
            while partial.stat().st_size != 64 + cut:
                if time.monotonic() >= until:
                    raise RuntimeError("the provider did not receive the cut prefix")
                time.sleep(0.1)
            (private / "revoke").touch()
            wait(f"upload interrupted at {cut}")
            assert (private / "rechecked").is_file()
            (private / "revoke").unlink()
            wait("upload remains pending")
            assert not retained.exists()
        # SIGKILL the VM, then the provider. Both reopen their own disk.
    with provider(private, host, port):
        with garden("alice", port) as (command, wait):
            wait("pending upload pinned")
            wait(f"upload starts at {cut}")
            wait("retained acknowledgment committed, upload pin released")
            inode = retained.stat().st_ino
            assert retained.stat().st_size == 64 + (size or fixture["length"])
            if size:
                with retained.open("rb") as stored:
                    assert stored.read(64) == descriptor
                    payload = hashlib.sha256()
                    while chunk := stored.read(1 << 20):
                        payload.update(chunk)
                    assert payload.digest() == digest
                print(f"provider occupied {retained.stat().st_blocks * 512} bytes", flush=True)
        with garden("alice", port) as (command, wait):
            wait("reopened retained receipt " + blob_id.hex())
            command(2)
            wait("existing retained copy verified")
            wait("retained acknowledgment committed, upload pin released")
            assert retained.stat().st_ino == inode and list(objects.iterdir()) == [retained]
    with provider(private, host, port):
        with garden("reader", port) as (command, wait):
            command(3)
            wait("signed-out reader verified original bytes")
            if size:
                wait("model fetched " + descriptor.hex() + " " + blob_id.hex())
            command(4)
            wait("signed-out put denied")
    if size:
        for actor in ("alice", "reader"):
            disk = private / (actor + ".img")
            print(f"{actor} disk occupied {disk.stat().st_blocks * 512} bytes", flush=True)
        print(f"verified {size} bytes, Blob ID {blob_id.hex()}", flush=True)
        return
    small = bytes.fromhex(json.loads((ROOT / "tests/blob-v1.json").read_text())["small"]["id"])
    with provider(private, host, port, damaged=True):
        with garden("reader", port) as (command, wait):
            for count in (1, 2, 3):
                command(5, small)
                wait("damaged transfer refused, blob absent", count)
            for count in (1, 2, 3):
                command(6, small)
                wait("interrupted fetch unavailable, blob absent", count)
            command(3, small)
            wait("signed-out reader verified original bytes")
    print(f"verified {fixture['length']} bytes, Blob ID {blob_id.hex()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable by VZ NAT")
    parser.add_argument("--size-mib", type=int, default=0,
                        help="ordinary safetensors file size (102400 for 100 GiB)")
    parser.add_argument("--volume", type=Path, default=Path("/tmp"),
                        help="provisioned local volume for the two Garden disks and provider")
    args = parser.parse_args()
    size = args.size_mib << 20
    if size and (size < 1 << 20 or shutil.disk_usage(args.volume).free < size * 3 + (2 << 30)):
        parser.error("the test requires space for three payloads and store metadata")
    os.umask(0o077)
    private = Path(tempfile.mkdtemp(prefix="garden-blob-", dir=args.volume))
    print(f"Private test data at {private}", flush=True)
    try:
        if size:
            subprocess.run(["xcrun", "clang", "-Wall", "-Wextra", "-Werror",
                            ROOT / "tests/blob/footprint.c", "-o", private / "vm-footprint"], check=True)
        acceptance(private, args.host, size)
    except BaseException:
        if size >= 4 << 30:
            print(f"Preserved provisioned disks and logs at {private}", flush=True)
        else:
            shutil.rmtree(private)
        raise
    shutil.rmtree(private)


if __name__ == "__main__":
    main()
