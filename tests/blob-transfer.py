#!/usr/bin/env python3
"""Filesystem step 6. Resume an upload, reopen its receipt and fetch from a fresh signed-out Garden."""
import argparse
from contextlib import contextmanager, ExitStack
import hashlib
import json
import mmap
import os
import re
import shutil
import struct
from pathlib import Path
import secrets
import shlex
import tarfile
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
# Nanoseconds since the epoch, also supplied by tests/blob/clock.c.
MODEL_TIME = 1796081973493784113
# One byte in the unfinished part and one byte still unsent at revocation.
LARGE_OFFSET = (4 << 30) + (16 << 20)
LARGE_OFFSET_MODEL = LARGE_OFFSET + 2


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


def profiles(private, dual=False, pq_server=False):
    objects = private / "objects"
    objects.mkdir()
    for actor in ("alice", "bob"):
        if dual:
            subprocess.run(["node", ROOT / "ap/testdata/account-proof-v1.mjs", private, actor], check=True)
        else:
            for suffix in ("id", "seed"):
                (private / f"{actor}.{suffix}").write_text(secrets.token_hex(16))
    for guest in ("reader", "signed-out", "wrong-length", "pressure"):
        (private / (guest + ".unlock")).write_bytes(secrets.token_bytes(32))
    openssl = os.environ.get("OPENSSL", "openssl")
    key_args = (["-newkey", "ML-DSA-65", "-provparam", "ml-dsa.output_formats=seed-only"]
                if pq_server else ["-newkey", "ed25519"])
    subprocess.run([openssl, "req", "-x509", *key_args,
                    "-nodes", "-days", "30", "-subj", "/CN=garden.test",
                    "-addext", "subjectAltName=DNS:garden.test", "-out", private / "tls.crt",
                    "-keyout", private / "tls.key"], check=True)
    if pq_server:
        subprocess.run([openssl, "x509", "-in", private / "tls.crt", "-noout", "-pubkey",
                        "-out", private / "tls.pub"], check=True)


def blob_key(digest):
    alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    value = int.from_bytes(digest, "big")
    result = ""
    while value:
        value, digit = divmod(value, 58)
        result = alphabet[digit] + result
    return "1" * (len(digest) - len(digest.lstrip(b"\0"))) + result


@contextmanager
def origin(private, host, args=None, peer=None):
    if args and args.s3_bucket:
        yield {"GARDEN_TEST_READ_BASE": args.read_base,
               "GARDEN_TEST_S3_REGION": args.s3_region, "GARDEN_TEST_S3_BUCKET": args.s3_bucket}
        return
    public = Path(tempfile.mkdtemp(prefix="public-", dir=private))
    env = {**os.environ, "GARDEN_TEST_PROFILES": str(private),
           "GARDEN_TEST_LISTEN": f"{host}:0", "GARDEN_TEST_PUBLIC_DIR": str(public)}
    if peer is None:
        peer = [os.environ["GARDEN_AP_FIXTURE"], "-test.run=^TestGardenBlobOrigin$"]
    with process(peer,
                 env=env, stdout=subprocess.PIPE, text=True) as proc:
        line = proc.stdout.readline().strip()
        if not line.startswith(host + ":"):
            raise RuntimeError(f"HTTP/3 origin failed to start: {line}")
        port = line.rsplit(":", 1)[1]
        yield {"GARDEN_TEST_READ_BASE": f"https://garden.test:{port}/objects", "GARDEN_TEST_PUBLIC_DIR": str(public)}


@contextmanager
def ap_stage(private, args, size):
    if not args.ap_ssh:
        yield private, []
        return
    # Reuse the operator's initially authenticated SSH session across reboots
    # of the fixture, including when the EC2 Instance Connect key has expired.
    control = str(private / "ssh-control")
    ssh = ["ssh", *(["-F", str(args.ap_ssh_config)] if args.ap_ssh_config else []), "-T", "-S", control, "-o", "StrictHostKeyChecking=yes",
           "-o", "BatchMode=yes", args.ap_ssh]
    subprocess.run([*ssh[:-1], "-MNf", ssh[-1]], check=True)
    remote = None
    complete = False
    try:
        def run(*cmd, **kwargs):
            return subprocess.run([*ssh, shlex.join(str(arg) for arg in cmd)], check=True, **kwargs)

        remote = Path(run("mktemp", "-d", "--tmpdir=" + str(args.ap_volume),
                          "garden-blob-XXXXXXXX", capture_output=True, text=True).stdout.strip())
        if remote.parent != args.ap_volume or not re.fullmatch(r"garden-blob-[a-zA-Z0-9]{8}", remote.name):
            raise RuntimeError("unexpected remote test directory")
        print(f"Private remote AP staging at {args.ap_ssh}:{remote}", flush=True)
        run("mkdir", "-m", "700", remote / "objects")
        # Send only generated test identities and the fixture TLS certificate.
        # The remote AP accesses S3 through its instance role.
        archive = private / "ap-fixture.tar"
        with tarfile.open(archive, "w") as tar:
            for name in ("alice.id", "alice.seed", "bob.id", "bob.seed", "alice.verifier", "bob.verifier", "tls.crt", "tls.key"):
                if name.endswith(".verifier") and not (private / name).exists():
                    continue
                if name.endswith(".seed") and (private / name).with_suffix(".verifier").exists():
                    continue
                tar.add(private / name, arcname=name)
        with archive.open("rb") as data:
            run("tar", "-xf", "-", "-C", remote, stdin=data)
        yield remote, ssh
        complete = True
    finally:
        if remote is not None and remote.parent == args.ap_volume and re.fullmatch(r"garden-blob-[a-zA-Z0-9]{8}", remote.name):
            if complete or size < 4 << 30:
                run("rm", "-rf", "--", remote)
            else:
                print(f"Preserved remote stage at {args.ap_ssh}:{remote}", flush=True)
        subprocess.run([*ssh[:-1], "-O", "exit", ssh[-1]], check=False)


@contextmanager
def provider(stage, bind, port, publication, ssh):
    settings = {"GARDEN_TEST_PROFILES": str(stage), "GARDEN_TEST_LISTEN": f"{bind}:{port}",
                "GARDEN_TEST_BLOBS": str(stage / "objects"), "GARDEN_TEST_BLOB_CONTROL": "1", **publication}
    cmd = [os.environ["GARDEN_AP_FIXTURE"], "-test.run=^TestGardenProfiles$"]
    env = {**os.environ, **settings}
    if ssh:
        cmd = [*ssh, shlex.join(["env", *(f"{k}={v}" for k, v in settings.items()), *cmd])]
        env = None
    with process(cmd, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        line = proc.stdout.readline().strip()
        if not line.startswith(bind + ":"):
            raise RuntimeError(f"provider failed to start: {line}")
        print(f"Garden AP listening on {line}, private state in {stage / 'objects'}", flush=True)

        def control(command):
            proc.stdin.write(command + "\n")
            proc.stdin.flush()
            return proc.stdout.readline().strip().split()

        try:
            yield line.rsplit(":", 1)[1], control
        finally:
            if ssh:
                state = control("state")
                if len(state) >= 5:
                    print(f"Remote AP peak RSS {state[4]} bytes", flush=True)
                proc.stdin.close()
                proc.wait(timeout=20)


def capacity(disk):
    report = subprocess.check_output([BUILD / "storeverify", disk], text=True)
    return int(re.search(r"(\d+) pages free", report)[1])


def cache_fixture(seed, n=(2 << 20) + 17):
    block = bytes(1 + (seed + i) % 251 for i in range(251))
    data = (block * (n // 251 + 1))[:n]
    digest = hashlib.sha256(data).digest()
    descriptor = b"GRDNBLB1" + struct.pack("<Qqq", n, 0, 0) + digest
    return hashlib.sha256(descriptor).digest(), digest


def range_acceptance(private, host, publication, garden):
    export, fetch, local_map, grant, read, export_range = 35, 36, 37, 39, 42, 43
    chunk = 2 << 20
    parts = []
    for i, n in enumerate([chunk, chunk, chunk, chunk, 97]):
        cycle = bytes((j + 17 * i) % 251 for j in range(251))
        part = bytearray((cycle * ((n + 250) // 251))[:n])
        part[:64] = bytes([224 + i]) * 64
        parts.append(bytes(part))
    payload = b"".join(parts)

    def digest(data):
        return hashlib.sha256(data).digest()

    manifest = b"".join(map(digest, parts))
    descriptor = b"GRDNBLB2" + struct.pack("<Q", len(payload)) + bytes(16) + digest(manifest)
    range_id = digest(descriptor)
    empty_descriptor = b"GRDNBLB2" + bytes(24) + digest(b"")
    empty_id = digest(empty_descriptor)

    def v1(body):
        return digest(b"GRDNBLB1" + struct.pack("<Q", len(body)) + bytes(16) + digest(body))

    public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
    observed = private / "read-log"
    sequence = 0

    def request(vm, op, offset=0, length=0, *, identity=range_id, status=0, result=None,
                online=True, reply_id=None):
        nonlocal sequence
        sequence += 1
        command, expect = vm
        command(14, bytes([op, sequence, int(online)]) + struct.pack("<qq", offset, length) + identity)
        count = len(result) if result is not None else 0
        expected = digest(result) if count else bytes(32) if status else identity
        if reply_id is not None:
            expected = reply_id
        expect(f"range reply {sequence} {status} {count} {expected.hex()}")

    # Every GET of any object is accounted for, including an unexpected
    # descriptor, whole payload, duplicate chunk or HTTP error body.
    def traffic(label, want):
        lines = observed.read_text().splitlines()
        expected = [f"GET /objects/{blob_key(digest(body))} {len(body)}" for body in want]
        assert lines == expected, (label, lines, expected)
        observed.write_text("")
        indices = [i for body in want for i, part in enumerate(parts) if body == part]
        total = sum(len(parts[i]) for i in indices)
        print(f"{label}: payload chunks {indices}, {total} payload bytes, {len(lines)} GETs", flush=True)

    with provider(private, host, "0", publication, []) as (port, _):
        with garden("switch", port, enroll=True, replace_account=True) as vm:
            request(vm, export_range, length=len(payload), identity=v1(payload), status=10)
            vm[1]("range publisher switched accounts after the first PUT")
            assert {p.name for p in public.iterdir()} == {blob_key(digest(parts[0])), blob_key(v1(parts[0]))}
            print("retired export refused, only the first chunk and its carrier were published", flush=True)
        with garden("alice", port, enroll=True) as vm:
            request(vm, export_range, length=len(payload), identity=v1(payload), reply_id=range_id)
            request(vm, export_range, identity=v1(b""), reply_id=empty_id)
        # The v1 carriers published above are fully fetchable. Re-export
        # the older of two resident carriers and check its source LRU link.
        observed.touch()
        with garden("range-lru", port, enroll=True) as vm:
            older, newer = parts[-1], parts[0]
            for body in (older, newer):
                request(vm, fetch, identity=v1(body))
                traffic("fetched range-export input", [(public / blob_key(v1(body))).read_bytes(), body])
            single = b"GRDNBLB2" + struct.pack("<Qqq", len(older), 0, 0) + digest(digest(older))
            request(vm, export_range, length=len(older), identity=v1(older), reply_id=digest(single))
            # Each retained PUT checks its carrier descriptor and the raw
            # object at the AP's publication base before acknowledging it.
            checks = []
            for body in (older, digest(older), single):
                checks.extend([f"GET /objects/{blob_key(v1(body))} 64",
                               f"HEAD /objects/{blob_key(digest(body))} 0"])
            assert observed.read_text().splitlines() == checks
            observed.write_text("")
            print("range export promoted the older v1 source after three retained PUTs", flush=True)
        for obj in [*parts, manifest, descriptor, b"", empty_descriptor]:
            assert (public / blob_key(digest(obj))).read_bytes() == obj
    # All digests are valid. The descriptor's length implies a 96-byte
    # final chunk, but the manifest names the publisher's 97-byte tail.
    short_desc = descriptor[:8] + struct.pack("<Q", len(payload) - 1) + descriptor[16:]
    short_id = digest(short_desc)
    (public / blob_key(short_id)).write_bytes(short_desc)
    with garden("wrong-length", port) as vm:
        request(vm, read, len(payload)-10, 1, identity=short_id, status=7)
        traffic("wrong-length final chunk", [short_desc, manifest, parts[-1]])
    with garden("wrong-length", port) as vm:
        request(vm, read, len(payload)-10, 1, identity=short_id, status=10, online=False)
        traffic("wrong-length chunk absent after reboot", [])
    with garden("reader", port) as vm:
        # The descriptor must match the supplied ID, then the manifest must
        # match the digest in that descriptor, before requesting payload.
        meta = public / blob_key(range_id)
        meta.write_bytes(descriptor[:32] + bytes(32))
        request(vm, read, 3, 23, status=7)
        meta.write_bytes(descriptor)
        listing = public / blob_key(digest(manifest))
        listing.write_bytes(manifest[32:] + manifest[:32])
        request(vm, read, 3, 23, status=7)
        descriptor_get = f"GET /objects/{blob_key(range_id)} 64"
        manifest_get = f"GET /objects/{blob_key(digest(manifest))} {len(manifest)}"
        assert observed.read_text().splitlines() == [descriptor_get, descriptor_get, manifest_get]
        observed.write_text("")
        listing.write_bytes(manifest)
        request(vm, read, len(payload)-19, 19, result=payload[-19:])
        traffic("repaired metadata on the same disk", [manifest, parts[-1]])
    # A separate empty disk establishes cold GET counts independently of
    # the metadata negative tests.
    observed.write_text("")
    with garden("signed-out", port) as vm:
        request(vm, read, 3, 23, result=payload[3:26])
        request(vm, read, len(payload)-19, 40, result=payload[-19:])
        traffic("cold start and end", [descriptor, manifest, parts[0], parts[-1]])
        request(vm, read, chunk-7, 32, result=payload[chunk-7:chunk+25])
        traffic("cross boundary", [parts[1]])
        request(vm, read, chunk-3, 11, result=payload[chunk-3:chunk+8])
        request(vm, read, len(payload), 0)
        request(vm, read, (1 << 63)-1, chunk)
        request(vm, read, -1, 1, status=2)
        request(vm, read, 0, -1, status=2)
        request(vm, read, 0, chunk+1, status=2)
        for identity in (range_id, v1(payload)):
            request(vm, grant, identity=identity, status=1)
            request(vm, local_map, identity=identity, status=1)
            request(vm, export, identity=identity, status=1)
        traffic("overlap, bounds and whole-blob checks", [])
        request(vm, read, 0, 17, identity=empty_id)
        traffic("empty blob", [empty_descriptor])

    with (private / "signed-out.img").open("rb") as disk, mmap.mmap(disk.fileno(), 0, access=mmap.ACCESS_READ) as image:
        present = [i for i, part in enumerate(parts) if image.find(part[:64]) >= 0]
        assert present == [0, 1, 4], present
        print(f"stopped reader disk contains payload markers {present}", flush=True)

    with garden("signed-out", port) as vm:
        # Mount the rebooted filesystem with its provider channel disconnected.
        request(vm, read, 3, 23, result=payload[3:26], online=False)
        request(vm, read, len(payload)-19, 40, result=payload[-19:], online=False)
        request(vm, read, chunk-7, 32, result=payload[chunk-7:chunk+25], online=False)
        request(vm, read, 2*chunk+7, 10, status=10, online=False)
        traffic("offline reboot", [])

    with garden("signed-out", port) as vm:
        obj = public / blob_key(digest(parts[2]))
        for bad in (bytes(chunk), parts[1]):
            obj.write_bytes(bad)
            request(vm, read, 2*chunk-3, 12, status=7)
        obj.write_bytes(parts[2])
        key = blob_key(digest(parts[2]))
        assert observed.read_text().splitlines() == [f"GET /objects/{key} {chunk}"] * 2
        observed.write_text("")
        (private / "cut-body").write_text(key)
        request(vm, read, 2*chunk, 23, status=7)
    assert observed.read_text().splitlines() == [f"GET /objects/{key} 16384"]
    (private / "cut-body").unlink()
    observed.write_text("")
    with garden("signed-out", port) as vm:
        request(vm, read, 2*chunk, 23, status=10, online=False)
    with garden("signed-out", port) as vm:
        request(vm, read, 2*chunk, 23, result=parts[2][:23])
        traffic("intact retry after interrupted transfer", [parts[2]])
        invalid = b"GRDNBLB1" + bytes(56)
        (public / blob_key(digest(invalid))).write_bytes(invalid)
        request(vm, read, 0, 1, identity=digest(invalid), status=7)
        traffic("malformed empty v1", [invalid])
        # The last carrier is a provider-published v1 whole blob.
        old = v1(parts[-1])
        request(vm, read, 2, 15, identity=old, status=2)
        olddesc = (public / blob_key(old)).read_bytes()
        traffic("v1 range-only miss", [olddesc])
        request(vm, fetch, identity=old)
        request(vm, read, 2, 15, identity=old, result=parts[-1][2:17])
        traffic("v1 whole fetch and local range", [olddesc, parts[-1]])
    print(f"verified range ID {range_id.hex()}, {len(payload)} payload bytes", flush=True)


def acceptance(private, host, publication, args, stage, ssh, size=0):
    fixture = json.loads((ROOT / "tests/blob-v1.json").read_text())["large"]
    blob_id = bytes.fromhex(fixture["id"])
    timeout = max(90, size // (64 << 10))
    # Match the guest's cut inside a part. Only completed bucket parts survive.
    cut = 65536
    if size > (16 << 20) + cut:
        cut += 16 << 20
    if size > LARGE_OFFSET:
        cut = LARGE_OFFSET + min(65536, size - LARGE_OFFSET - 1)
    resume = cut
    if "GARDEN_TEST_PUBLIC_DIR" not in publication:
        part_size = max(16, (size + (10000 << 20) - 1) // (10000 << 20)) << 20
        resume = cut // part_size * part_size
    bind, port = args.ap_listen.rsplit(":", 1) if ssh else (host, "0")

    anchor = private / ("tls.pub" if args.pq_server else "tls.crt")

    @contextmanager
    def garden(actor, port, enroll=False, replace_account=False, read_base=None):
        disk = private / (actor + ".img")
        if not disk.exists():
            with disk.open("xb") as f:
                disk_size = size + size // 4 + (1 << 30)
                f.truncate(256 << 20 if actor == "pressure" else (disk_size + 4095) & ~4095)
        endpoint = private / (actor + ".sock")
        endpoint.unlink(missing_ok=True)
        unlock = private / (actor + ".vault")
        unlock.unlink(missing_ok=True)
        log = private / (actor + ".console")
        mac = bytearray(hashlib.sha256(f"blob test {private} {actor}".encode()).digest()[:6])
        mac[0] = (mac[0] & 0xfc) | 2
        words = ("console=hvc0 driver_async_probe=virtio-pci first=5 "
                 "gateway=0 source=1 quic=2 gardenap=3 apsetup=1 vault=4 prog0=/tests/blob_worker.g.bin prog1=/tests/blob_cache.g.bin "
                 "-- /apps/gateway.g.bin /apps/source.bin /apps/quicprovider.g.bin /tests/blob_transfer.g.bin "
                 "/apps/vault.g.bin /apps/init.bin")
        if args.ranges:
            words = words.replace(" -- ", " prog2=/tests/range_worker.g.bin -- ")
        with ExitStack() as stack:
            # VZ releases a killed VM's disk attachment asynchronously.
            for attempt in range(12):
                out = stack.enter_context(log.open("wb"))
                vm = stack.enter_context(process(
                    [BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", words, "2048", "4",
                     f"disk={disk}", "network=1", "mac=" + mac.hex(":"), f"agent={endpoint}", f"vault={unlock}"],
                    stdout=out, stderr=out))
                try:
                    wait_for("is the source cell", log, vm)
                    break
                except RuntimeError:
                    if attempt == 11 or "storage device attachment is invalid" not in log.read_text(errors="replace"):
                        raise
                    stack.close()
                    time.sleep(0.5)
            provision = ["node", ROOT / "host/macos/profile.mjs", endpoint, host, port, "garden.test",
                    anchor, private / (actor + ".unlock")]
            def account_args(account):
                return [(private / (account + ".id")).read_text(), private / (account + ".seed"), account + "@example.invalid"]
            env = {**os.environ, "GARDEN_BLOB_READ_BASE": publication["GARDEN_TEST_READ_BASE"] if read_base is None else read_base}
            if not env["GARDEN_BLOB_READ_BASE"]:
                env.pop("GARDEN_BLOB_CA", None)
            elif args.read_ca:
                env["GARDEN_BLOB_CA"] = str(args.read_ca)
            subprocess.run(provision + (account_args("alice") if enroll else []), check=True, timeout=25, env=env)
            wait_for("quicprovider.g.bin", log, vm)
            wait_for("blob profile enrolled=" + ("1" if enroll or actor == "alice" else "0"), log, vm)
            if replace_account:
                subprocess.run(provision + account_args("bob"), check=True, timeout=25, env=env)

            def command(op, identifier=None):
                body = bytes([0xff, op]) + (blob_id if identifier is None else identifier)
                subprocess.run(["node", ROOT / "host/macos/profile.mjs", "--record", endpoint],
                               input=body, check=True, timeout=10)
            yield command, lambda marker, count=1: wait_for(marker, log, vm, count, timeout)
            if size:
                # VZ runs the guest in an XPC service that owns the block device.
                pid = subprocess.check_output(
                    ["lsof", "-nP", "-t", "-a", "-c", "com.apple.Virt", "--", disk], text=True
                ).strip()
                peak = subprocess.check_output([private / "vm-footprint", pid], text=True).strip()
                print(f"{actor} VM peak physical footprint {peak} bytes", flush=True)

    public_cache = not size and "GARDEN_TEST_PUBLIC_DIR" in publication
    selected, selected_payload = cache_fixture(0)
    pressure_size = (12 << 20) + 17
    pressure_blobs = [cache_fixture(seed, pressure_size)[0] for seed in (0, 1)]

    def publish_pressure(command, wait):
        for seed, blob in enumerate(pressure_blobs):
            command(14, bytes([seed, 1]) + bytes(30))
            wait("cache: exported " + blob.hex())

    def drop_selected():
        with garden("reader", port) as (command, wait):
            command(15, selected)
            wait("cache: fetched verified " + selected.hex())
            command(18, selected)
            wait("cache: prepared shared payload and local put")
        before = capacity(private / "reader.img")
        with garden("reader", port) as (command, wait):
            command(16, selected)
            wait("cache: dropped selected ID")
        after = capacity(private / "reader.img")
        assert (after - before) * 4096 >= (2 << 20), (before, after)
        print(f"selected eviction freed {after - before} pages ({(after - before) * 4096} bytes)")
        path = Path(publication["GARDEN_TEST_PUBLIC_DIR"]) / blob_key(selected_payload)
        intact = path.read_bytes()
        with garden("reader", port) as (command, wait):
            path.write_bytes(intact[:65536])
            command(17, selected)
            wait("cache: interrupted fetch left a local miss")
            path.write_bytes(intact)
            command(15, selected)
            wait("cache: fetched verified " + selected.hex())
        capacity(private / "reader.img")

    def pressure_cases():
        disk = private / "pressure.img"
        with garden("pressure", port) as (command, wait):
            for blob in pressure_blobs:
                command(15, blob)
                wait("cache: fetched verified " + blob.hex())
            command(19)
            wait("cache: reached disk admission limit")
        free = capacity(disk)
        seed = private / "pressure-seed.img"
        disk.rename(seed)
        for mode, outcome in ((20, "B evicted, A intact"), (21, "A evicted, pinned B intact"),
                              (22, "both intact, write absent"), (25, "both evicted, 15 MiB file intact")):
            shutil.copyfile(seed, disk)
            with garden("pressure", port) as (command, wait):
                command(mode, pressure_blobs[0] if mode == 20 else None)
                wait("cache: write returned Full" if mode == 22 else "cache: write committed")
            after = capacity(disk)
            if mode != 22:
                assert after > free, (free, after)
            with garden("pressure", port) as (command, wait):
                command(23, bytes([mode]) + bytes(31))
                wait("cache: reopened " + outcome)
            capacity(disk)
            print(f"{outcome}. Free store pages {free} -> {after}, "
                  f"durable file bytes {(0 if mode == 22 else 15 if mode == 25 else 1) << 20}")
            disk.unlink()

        # With no opens since reboot, receipt order breaks the tie. Fetch a
        # third body through HTTP/3, then check all three IDs on the next boot.
        shutil.copyfile(seed, disk)
        with garden("pressure", port) as (command, wait):
            command(15, selected)
            wait("cache: fetched verified " + selected.hex())
        after = capacity(disk)
        assert after > free, (free, after)
        with garden("pressure", port) as (command, wait):
            for blob, state in ((pressure_blobs[0], "missing"), (pressure_blobs[1], "present"),
                                (selected, "present")):
                command(24, blob)
                wait(f"cache: {state} {blob.hex()}")
        capacity(disk)
        print(f"HTTP/3 fetch evicted A on the reboot tie. Free store pages {free} -> {after}")

    if args.cache:
        if not public_cache:
            raise ValueError("the cache fixtures require the local disposable read origin")
        with provider(stage, bind, port, publication, ssh) as (port, _):
            with garden("alice", port, enroll=True) as (command, wait):
                command(14, bytes(32))
                wait("cache: exported " + selected.hex())
                if args.cache == "pressure":
                    publish_pressure(command, wait)
        if args.cache == "pressure":
            pressure_cases()
        else:
            drop_selected()
        return


    if args.ranges:
        return range_acceptance(private, host, publication, garden)

    # RETAINED identifies the uploaded blob even on an upload-only profile
    # and when the guest still has an obsolete read path.
    if public_cache:
        with provider(stage, bind, port, publication, ssh) as (bound, _):
            for base in ("", publication["GARDEN_TEST_READ_BASE"] + "/obsolete"):
                with garden("alice", bound, enroll=True, read_base=base) as (command, wait):
                    command(14, bytes(32))
                    wait("cache: exported " + selected.hex())
        print("upload-only and obsolete-base exports kept their local copies", flush=True)
    private_id = None
    with provider(stage, bind, port, publication, ssh) as (port, control):
        with garden("alice", port, enroll=True) as (command, wait):
            if public_cache:
                command(14, bytes(32))
                wait("cache: exported " + selected.hex())
                publish_pressure(command, wait)
            other_account = bytes.fromhex((private / "bob.id").read_text())
            command(4, other_account + bytes(16))
            wait("other account put denied")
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
                print(f"sealed {size} bytes, SHA-256 {digest.hex()}, Blob ID {blob_id.hex()}", flush=True)
                command(8)
            else:
                command(11)
                wait("private blob upload complete")
                match = re.search(rb"private blob retained ([0-9a-f]{64}) ([0-9a-f]{64})",
                                  (private / "alice.console").read_bytes())
                assert match
                private_id, payload_id = (bytes.fromhex(value.decode()) for value in match.groups())
                if "GARDEN_TEST_PUBLIC_DIR" in publication:
                    public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
                    desc = (public / blob_key(private_id)).read_bytes()
                    payload = (public / blob_key(payload_id)).read_bytes()
                    assert len(desc) == 152 and desc[:8] == b"GRDNEBL1"
                    assert len(payload) == 16503 + 2 * 16
                    assert hashlib.sha256(desc).digest() == private_id
                    assert hashlib.sha256(payload).digest() == payload_id
                    subprocess.run(["go", "run", ROOT / "tests/blob/private.go",
                                    public / blob_key(private_id), public / blob_key(payload_id)], check=True)
                    plain = bytes((7 + i * 13) % 251 for i in range(16503))
                    raw_id = hashlib.sha256(plain).digest()
                    inner = b"GRDNBLB1" + struct.pack("<Qqq", len(plain), 123456789, 987654321) + raw_id
                    assert raw_id not in desc and inner not in desc and plain[:64] not in payload
                    assert not (public / blob_key(raw_id)).exists()
                    assert not (public / blob_key(hashlib.sha256(inner).digest())).exists()
                    for wire, digest in ((desc, private_id), (payload, payload_id)):
                        outer = b"GRDNBLB1" + struct.pack("<Qqq", len(wire), 0, 0) + digest
                        assert (public / blob_key(hashlib.sha256(outer).digest())).read_bytes() == outer
                command(1)
            wait(f"upload prefix sent {cut}")
            until = time.monotonic() + 60
            while control("state")[:3] != ["state", str(resume), "1"]:
                if time.monotonic() >= until:
                    raise RuntimeError("the provider did not receive the cut prefix")
                time.sleep(0.1)
            assert control("revoke") == ["revoked"]
            wait(f"upload interrupted at {cut}")
            assert control("state")[:4] == ["state", str(resume), "1", "true"]
            assert control("restore") == ["restored"]
            wait("upload remains pending")
        # SIGKILL the VM, then the provider. Both reopen their own disk.
    with provider(stage, bind, port, publication, ssh) as (_, control):
        with garden("alice", port) as (command, wait):
            wait("pending upload pinned")
            wait(f"upload starts at {resume}")
            wait("retained acknowledgment committed, upload pin released")
            wait("quic: garden-ap/3 X25519MLKEM768 (0x11ec) full")
            assert control("state")[:3] == ["state", "-1", "0"], "a published partial remains in private staging"
            if "GARDEN_TEST_PUBLIC_DIR" in publication and size:
                public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
                assert (public / blob_key(blob_id)).read_bytes() == descriptor
                with (public / blob_key(digest)).open("rb") as stored:
                    actual = hashlib.sha256()
                    for chunk in iter(lambda: stored.read(1 << 20), b""):
                        actual.update(chunk)
                    assert actual.digest() == digest
        with garden("alice", port) as (command, wait):
            wait("reopened retained receipt " + blob_id.hex())
            command(2)
            wait("existing retained copy verified")
            wait("retained acknowledgment committed, upload pin released")
            assert control("state")[:3] == ["state", "-1", "0"]
        state = control("state")
        if len(state) != 7 or int(state[5]) < 1 or int(state[6]) != 0:
            raise RuntimeError(f"Go AP did not observe authenticated hybrid connections: {state}")
        # Denial comes from the guest grant boundary while the AP is available.
        with garden("signed-out", port) as (command, wait):
            command(4, bytes(32))
            wait("signed-out put denied")
        after_denial = control("state")
        if len(after_denial) != 7 or after_denial[5:] != state[5:]:
            raise RuntimeError("signed-out upload opened an AP connection")
    # A first-launch reader has the read origin in its profile while the AP is offline.
    with garden("reader", port) as (command, wait):
        if private_id is not None:
            command(12, private_id)
            wait("private blob fetched and authenticated")
        command(3)
        wait("signed-out reader verified original bytes")
        if size:
            wait("model fetched " + descriptor.hex() + " " + blob_id.hex())
    if public_cache:
        drop_selected()
        pressure_cases()
    if private_id is not None:
        with garden("reader", port) as (command, wait):
            command(13, private_id)
            wait("private blob reopened offline")
    if size:
        for actor in ("alice", "reader"):
            disk = private / (actor + ".img")
            print(f"{actor} disk occupied {disk.stat().st_blocks * 512} bytes", flush=True)
        print(f"verified {size} bytes, Blob ID {blob_id.hex()}", flush=True)
        return
    if "GARDEN_TEST_PUBLIC_DIR" in publication:
        small = json.loads((ROOT / "tests/blob-v1.json").read_text())["small"]
        identifier = bytes.fromhex(small["id"])
        descriptor = bytes.fromhex(small["descriptor"])
        public = Path(publication["GARDEN_TEST_PUBLIC_DIR"])
        meta = public / blob_key(identifier)
        data = public / blob_key(descriptor[32:])
        vectors = json.loads((ROOT / "tests/blob-v1.json").read_text())
        with garden("reader", port) as (command, wait):
            for count, (raw, body) in enumerate(((bytes(64), b"abc"), (descriptor, b"ab"), (descriptor, b"bad")), 1):
                meta.write_bytes(raw)
                data.write_bytes(body)
                command(5, identifier)
                wait("damaged transfer refused, blob absent", count)
            data.write_bytes(b"abc")
            command(3, identifier)
            wait("signed-out reader verified original bytes")
            # A missing payload leaves the blob absent until a complete retry.
            empty = vectors["empty"]
            identifier = bytes.fromhex(empty["id"])
            record = bytes.fromhex(empty["descriptor"])
            (public / blob_key(identifier)).write_bytes(record)
            command(6, identifier)
            wait("interrupted fetch unavailable, blob absent")
            (public / blob_key(record[32:])).write_bytes(b"")
            command(3, identifier)
            wait("signed-out reader verified original bytes", 2)
            later = vectors["later"]
            identifier = bytes.fromhex(later["id"])
            (public / blob_key(identifier)).write_bytes(bytes.fromhex(later["descriptor"]))
            command(3, identifier)
            wait("signed-out reader verified original bytes", 3)
    print(f"verified {fixture['length']} bytes, Blob ID {blob_id.hex()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", choices=("drop", "pressure"), help="run just one local cache acceptance step")
    parser.add_argument("--host", required=True, help="AP IPv4 address reachable by the Garden VMs")
    parser.add_argument("--ap-ssh", help="isolated Linux AP SSH destination (verified host key)")
    parser.add_argument("--ap-ssh-config", type=Path, help="optional OpenSSH config for the AP host")
    parser.add_argument("--ap-volume", type=Path, help="absolute remote AP staging mount")
    parser.add_argument("--ap-listen", help="remote AP private bind IPv4:UDP-port")
    model = parser.add_mutually_exclusive_group()
    model.add_argument("--ranges", action="store_true", help="exercise verified public ranges on the disposable HTTP/3 origin")
    model.add_argument("--size-mib", type=int, default=0, help="ordinary safetensors file size in MiB")
    model.add_argument("--size-bytes", type=int, help="exact ordinary safetensors file size in bytes")
    model.add_argument("--large-offset", action="store_true",
                       help="smallest model that tests a torn part and a durable restart offset above 4 GiB")
    parser.add_argument("--volume", type=Path, default=Path("/tmp"),
                        help="provisioned local volume for the two Garden disks and provider")
    parser.add_argument("--read-base", help="HTTP/3 custom domain of the object store")
    parser.add_argument("--read-ca", type=Path, help="PEM trust root for the Garden read origin")
    parser.add_argument("--s3-bucket", help="private S3 bucket writable by the test host's instance role")
    parser.add_argument("--s3-region")
    parser.add_argument("--dual", action="store_true", help="use recovered dual account credentials")
    parser.add_argument("--pq-server", action="store_true",
                        help="authenticate the Go AP with a pinned ML-DSA-65 key")
    args = parser.parse_args()
    s3 = (args.s3_bucket, args.s3_region, args.read_base)
    if args.ranges and (any(s3) or args.ap_ssh):
        parser.error("--ranges uses a disposable local origin")
    if any(s3) and not (all(s3) and args.ap_ssh):
        parser.error("S3 runs require a remote instance role, S3 bucket, region, and read base")
    if not os.environ.get("GARDEN_AP_FIXTURE"):
        parser.error("set GARDEN_AP_FIXTURE to the AP test binary")
    remote = (args.ap_ssh, args.ap_volume, args.ap_listen)
    if any(remote) and (not all(remote) or not args.s3_bucket
                        or not args.ap_volume.is_absolute() or args.ap_ssh.startswith("-")):
        parser.error("remote runs require SSH, an absolute stage mount, a bind IPv4:port, and an S3 bucket")
    if args.ap_listen:
        try:
            bind, port = args.ap_listen.rsplit(":", 1)
            socket.inet_pton(socket.AF_INET, bind)
            if not 0 < int(port) < 65536:
                raise ValueError()
        except (OSError, ValueError):
            parser.error("invalid AP bind IPv4:port")
    size = args.size_bytes if args.size_bytes is not None else args.size_mib << 20
    if args.large_offset:
        size = LARGE_OFFSET_MODEL
    copies = 2 if args.read_base else 3
    if size and (size < 1 << 20 or shutil.disk_usage(args.volume).free < size * copies + (2 << 30)):
        parser.error("the Mac requires space for both Garden disks, metadata, and any local provider")
    os.umask(0o077)
    private = Path(tempfile.mkdtemp(prefix="garden-blob-", dir=args.volume))
    print(f"Private test data at {private}", flush=True)
    try:
        if size:
            subprocess.run(["xcrun", "clang", "-Wall", "-Wextra", "-Werror",
                            ROOT / "tests/blob/footprint.c", "-o", private / "vm-footprint"], check=True)
        profiles(private, args.dual, args.pq_server)
        peer = None
        if args.ranges:
            binary = private / "resource-origin"
            # ML-DSA TLS uses the same Go toolchain as the PQ AP fixture.
            env = {**os.environ, "GOTOOLCHAIN": "go1.27.4+auto"} if args.pq_server else None
            subprocess.run(["go", "test", "-c", "-o", binary, "."], cwd=ROOT / "tests/quic/peer", check=True, env=env)
            peer = [binary, "-test.run=^TestResourceOrigin$"]
        with origin(private, args.host, args, peer) as publication, ap_stage(private, args, size) as (stage, ssh):
            acceptance(private, args.host, publication, args, stage, ssh, size)
    except BaseException:
        if size >= 4 << 30:
            print(f"Preserved provisioned disks and logs at {private}", flush=True)
        else:
            shutil.rmtree(private)
        raise
    shutil.rmtree(private)


if __name__ == "__main__":
    main()
