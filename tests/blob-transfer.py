#!/usr/bin/env python3
"""Filesystem step 6. Resume an upload, reopen its receipt and fetch from a fresh signed-out Garden."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


@contextmanager
def process(args, **kwargs):
    with subprocess.Popen(args, **kwargs) as proc:
        try:
            yield proc
        finally:
            proc.kill()
            proc.wait(timeout=10)


def wait_for(marker, log, proc, count=1):
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline and proc.poll() is None:
        data = log.read_bytes()
        if data.count(marker.encode()) >= count:
            print(marker, flush=True)
            return
        if b": fault:" in data or b"panicked:" in data:
            break
        time.sleep(.03)
    raise RuntimeError(f"expected {marker}\n{log.read_text(errors='replace')[-8000:]}")


def profiles(private):
    objects = private / "objects"
    objects.mkdir()
    for actor in ("alice", "bob"):
        for suffix in ("id", "seed"):
            (private / f"{actor}.{suffix}").write_text(secrets.token_hex(16))
    (private / "reader.unlock").write_bytes(secrets.token_bytes(32))
    subprocess.run([os.environ.get("OPENSSL", "openssl"), "req", "-x509", "-newkey", "ed25519",
                    "-nodes", "-days", "1", "-subj", "/CN=garden.test",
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
    with process([BUILD / "blob-test-ap", "-test.run=^TestGardenProfiles$"],
                 cwd=ROOT / "ap", env=env, stdout=subprocess.PIPE, text=True) as proc:
        line = proc.stdout.readline().strip()
        if not line.startswith(host + ":"):
            raise RuntimeError(f"provider failed to start: {line}")
        yield line.rsplit(":", 1)[1]


def acceptance(private, host):
    fixture = json.loads((ROOT / "tests/blob-v1.json").read_text())["large"]
    blob_id = bytes.fromhex(fixture["id"])
    profiles(private)
    objects = private / "objects"

    @contextmanager
    def garden(actor, port, enroll=False):
        disk = private / (actor + ".img")
        if not disk.exists():
            with disk.open("xb") as f:
                f.truncate(1 << 30)
        endpoint = private / (actor + ".account")
        endpoint.unlink(missing_ok=True)
        log = private / (actor + ".console")
        mac = bytearray(hashlib.sha256(f"blob test {ROOT} {actor}".encode()).digest()[:6])
        mac[0] = (mac[0] & 0xfc) | 2
        words = ("console=hvc0 driver_async_probe=virtio-pci first=4 "
                 "gateway=0 source=1 quic=2 quic_client=3 peer=3 prog0=/tests/blobworker.g.bin "
                 "-- /apps/gateway.bin /apps/source.bin /apps/quic.bin /tests/blobtransfer.g.bin /apps/init.bin")
        with log.open("wb") as out, process(
                [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", words, "2048", "4",
                 f"disk={disk}", "network=1", "mac=" + mac.hex(":"), "agent=" + str(private / "agent"),
                 "peer=" + str(private / "peer"), f"account={endpoint}"], stdout=out, stderr=out) as vm:
            wait_for("is the source cell", log, vm)
            args = ["node", ROOT / "host/macos/profile.mjs", endpoint, host, port, "garden.test",
                    private / "tls.crt", private / (actor + ".unlock")]
            if enroll:
                args += [(private / "alice.id").read_text(), private / "alice.seed"]
            subprocess.run(args, check=True, timeout=15)
            wait_for("blob profile enrolled=" + ("1" if actor == "alice" else "0"), log, vm)

            def command(op, identifier=blob_id):
                with socket.socket(socket.AF_UNIX) as sock:
                    sock.connect(str(endpoint))
                    sock.sendall(bytes([0, 33, op]) + identifier)
            yield command, lambda marker, count=1: wait_for(marker, log, vm, count)

    retained = objects / blob_id.hex()
    with provider(private, host, "0") as port:
        with garden("alice", port, enroll=True) as (command, wait):
            command(1)
            wait("upload interrupted at 16384")
            wait("upload remains pending")
            assert not retained.exists()
        # SIGKILL the VM, then the provider. Both reopen their own disk.
    with provider(private, host, port):
        with garden("alice", port) as (command, wait):
            wait("pending upload pinned")
            wait("upload starts at 16384")
            wait("retained acknowledgment committed, upload pin released")
            inode = retained.stat().st_ino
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
            command(4)
            wait("signed-out put denied")
    small = bytes.fromhex(json.loads((ROOT / "tests/blob-v1.json").read_text())["small"]["id"])
    with provider(private, host, port, damaged=True):
        with garden("reader", port) as (command, wait):
            for count in (1, 2, 3):
                command(5, small)
                wait("damaged transfer refused, blob absent", count)
            for count in (1, 2):
                command(6, small)
                wait("interrupted fetch unavailable, blob absent", count)
            command(3, small)
            wait("signed-out reader verified original bytes")
    print(f"verified {fixture['length']} bytes, Blob ID {blob_id.hex()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Mac IPv4 address reachable by VZ NAT")
    args = parser.parse_args()
    os.umask(0o077)
    subprocess.run(["go", "-C", str(ROOT / "ap"), "test", "-c", "-o", str(BUILD / "blob-test-ap"), "."],
                   check=True)
    with tempfile.TemporaryDirectory(prefix="garden-blob-", dir="/tmp") as tmp:
        acceptance(Path(tmp), args.host)


if __name__ == "__main__":
    main()
