#!/usr/bin/env python3
"""A binary of more than 1 MiB through the binary cache: pushed in pieces,
started, kept across a killed VM, staged in a root as a role, collected.
And a device filled with binaries, collected."""
from pathlib import Path
import hashlib
import os
import re
import shutil
import signal
import socket
import struct
import subprocess
import tempfile
import time
import uuid

root = Path(__file__).resolve().parents[1]
build = root / "_build"
name = "bincache" + uuid.uuid4().hex[:8]
disk = build / (name + ".store.img")
PIECE = (1 << 20) - 16  # AGENT_RECORD_MAX less a struct agent_push
AGENT_PUSH, AGENT_PIN, AGENT_DONE = 10, 12, 107
SYS_E_INVALID, SYS_E_FULL, INIT_E_TOOBIG = -1, -5, -33
MORE = 2  # AGENT_PUSH_MORE


def garden(op, *args, check=True):
    result = subprocess.run([build / "garden", op, "-n", name, *args], cwd=root,
                            capture_output=True, text=True, timeout=120)
    if check and result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return result.stdout + result.stderr


def boot():
    garden("boot", "offscreen=1", "service=0", "gateway=0", "_build/apps/gateway.g.bin")


def fixture(directory, source):
    out = directory / source
    out.mkdir()
    subprocess.run([build / "app-backend", "--direct", build / "app.env",
                    root / "tests/fixtures" / (source + ".c"), out], check=True)
    return out / "app.bin"


def large_gateway(directory):
    # Grow the real G gateway at link time. This relocates its writable
    # data and BSS and keeps its asset manifest and program trailer last.
    (directory / "pad.ld").write_text(
        "SECTIONS { .gateway_padding : { BYTE(1) . += 2M; } } INSERT AFTER .rodata;\n")
    subprocess.run(["/bin/sh", "-ec", """
        . _build/app.env
        $APP_LD $APP_OBJS _build/obj/apps/gateway.g.o -Wl,-T,"$1/pad.ld" -o "$1/gateway.elf"
        $APP_OBJCOPY -O binary "$1/gateway.elf" "$1/gateway.bin"
    """, "large-gateway", directory], cwd=root, check=True)
    return directory / "gateway.bin"


def piece(port, total, offset, data):
    """One PUSH record on the agent port: its DONE's result."""
    port.sendall(struct.pack("<IIQQ", AGENT_PUSH, 16 + len(data), total, offset) + data)
    reply = port.makefile("rb")
    while True:
        kind, size = struct.unpack("<II", reply.read(8))
        body = reply.read(size)
        if kind == AGENT_DONE:
            return struct.unpack_from("<q", body, 8)[0]


def push(port, size, seed):
    """A binary of size bytes that no other seed gives, piece by piece: the last result."""
    block = hashlib.sha256(bytes([seed % 256, seed // 256])).digest() * (1 << 15)
    result = MORE
    at = 0
    while at < size and result == MORE:
        n = min(PIECE, size - at)
        start = at % len(block)
        result = piece(port, size, at, (block + block)[start:start + n])
        at += n
    return result


def pin(port, digest, label):
    """One PIN record: its result."""
    payload = digest + label.encode().ljust(248, b"\0")
    port.sendall(struct.pack("<II", AGENT_PIN, len(payload)) + payload)
    reply = port.makefile("rb")
    while True:
        kind, size = struct.unpack("<II", reply.read(8))
        body = reply.read(size)
        if kind == AGENT_DONE:
            return struct.unpack_from("<q", body, 8)[0]


def kill(pid):
    """The VM's process killed, and gone before anything opens its disk again."""
    os.kill(pid, signal.SIGKILL)
    for turn in range(100):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.1)
    raise TimeoutError("the VM's process did not end within 10 s")


def owned(store):
    """The Spaces the store owns: the cache's binaries."""
    return sum(1 for line in garden("spaces").splitlines() if line.endswith("owned by " + store))


with tempfile.TemporaryDirectory(dir=build) as temp:
    temp = Path(temp)
    big = fixture(temp, "binary-cache-big")
    image = bytearray(big.read_bytes())
    at = image.index(b"binary-cache-big") + 16
    fill = 3 << 20
    image[at:at + fill] = bytes((i * 7 + (i >> 12) * 13 + (i >> 21)) & 0xff for i in range(fill))
    big.write_bytes(image)
    digest = hashlib.sha256(image).hexdigest()
    assert len(image) > 3 << 20
    gateway = large_gateway(temp)
    assert gateway.stat().st_size > 2 << 20
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    try:
        boot()
        # In pieces: stored, then held; listed at its size; started, and the
        # cell finds every byte the one pushed.
        line = garden("push", big)
        assert digest in line and f"{len(image)} bytes, stored" in line, line
        assert "held already" in garden("push", big)
        assert f"binary {digest}: {len(image)} bytes" in garden("binaries")
        store = re.search(r"owned by ([0-9a-f]{32})", garden("spaces"))[1]
        assert owned(store) == 1

        # What a push refuses: a piece that does not begin a binary with none
        # begun, one out of order, one past the total, a total past the
        # largest binary the cache stores. A refused push leaves no binary and no Space.
        with socket.socket(socket.AF_UNIX) as port:
            port.connect(str(build / (name + ".sock")))
            port.settimeout(60)  # for one answer
            other = bytes([7]) * (PIECE + 4096)
            assert piece(port, len(other), PIECE, other[PIECE:]) == SYS_E_INVALID
            assert piece(port, len(other), 0, other[:PIECE]) == MORE
            assert piece(port, len(other), 4096, other[PIECE:]) == SYS_E_INVALID
            assert piece(port, len(other), PIECE, other[PIECE:]) == SYS_E_INVALID  # that push ended
            assert piece(port, len(other), 0, other[:PIECE]) == MORE
            assert piece(port, len(other), PIECE, other[PIECE:] + b"x") == SYS_E_INVALID
            maximum = 511 * (2 << 20) - (512 << 10)  # initial RAM less SYS_POOL_MIN
            assert piece(port, maximum, 0, other[:4096]) == MORE
            assert piece(port, maximum + 1, 0, other[:4096]) == INIT_E_TOOBIG
            # One begun and left: the next takes its place.
            assert piece(port, len(other), 0, other[:PIECE]) == MORE
            assert piece(port, 3, 0, b"abc") == 0
        listing = garden("binaries")
        assert hashlib.sha256(b"abc").hexdigest() in listing and "2 binaries" in listing, listing
        assert owned(store) == 2

        # PUSH commits without SYNC. The big cell checks its bytes and
        # waits for both pushes to be durable before we kill the VM.
        assert "exited with 0" in garden("start", "-w", "30", digest, "big")
        kill(int((build / (name + ".pid")).read_text()))
        subprocess.run([build / "storeverify", disk], check=True, capture_output=True)
        for turn in range(10):  # the killed VM's helper may hold the disk a moment longer
            try:
                boot()
                break
            except RuntimeError as error:
                if "storage device attachment is invalid" not in str(error) or turn == 9:
                    raise
                time.sleep(1)
        listing = garden("binaries")
        assert f"binary {digest}: {len(image)} bytes" in listing
        assert hashlib.sha256(b"abc").hexdigest() in listing and owned(store) == 2
        assert "exited with 0" in garden("start", "-w", "30", digest, "big")

        # A root with a role of more than 1 MiB, the gateway that answers here.
        staged = garden("stage", "bedrock=_build/bedrock", "init=_build/apps/init.bin", f"gateway={gateway}")
        rooted = re.search(r"staged the root ([0-9a-f]{64})", staged)[1]
        assert "it is current and good" in garden("activate", rooted)
        role = hashlib.sha256(gateway.read_bytes()).hexdigest()
        assert f"binary {role}: {gateway.stat().st_size} bytes" in garden("binaries")
        assert "exited with 0" in garden("start", "-w", "30", digest, "big")

        # Collected once nothing names it, and its Space with it.
        before = owned(store)
        garden("unpin", "app/big")
        assert "2 binaries deleted" in garden("collect")  # the big one, and abc
        listing = garden("binaries")
        assert digest not in listing and role in listing, listing
        assert owned(store) == before - 2
        assert "runs big" not in garden("start", digest, "big", check=False)

        # Open the disposable cache under its own label on an isolated
        # share. The first sweep batch now has no Space to retire.
        garden("halt")
        share = temp / "share"
        apps = share / "_build/apps"
        apps.mkdir(parents=True)
        shutil.copyfile(fixture(temp, "cache-stale"), apps / "init.bin")
        seeded = subprocess.run([build / "vzrun", build / "linux/Image", build / "initramfs.cpio",
                                 "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/_build/apps/init.bin",
                                 "2048", "4", f"share={share}", f"disk={disk}"], cwd=root,
                                capture_output=True, text=True, check=True, timeout=60)
        assert "cell 0: exit 0:" in seeded.stdout + seeded.stderr, seeded
        boot()
        stale = [f"binary {i:064x}:" for i in range(1, 17)]
        listing = garden("binaries")
        assert all(row in listing for row in stale)

        # A full device. Binaries are stored until the store has no room,
        # none pinned, and a pin is moved until init's own store has writes
        # the device has no room for either. The collection runs all the
        # same, since it is what makes room, and then a push stores.
        with socket.socket(socket.AF_UNIX) as port:
            port.connect(str(build / (name + ".sock")))
            port.settimeout(60)  # for one answer
            last = bytes([3]) * 32
            assert pin(port, last, "moved") == 0
            stored = 0
            for size in (64 << 20, 8 << 20, 1 << 20, 1 << 16):
                while push(port, size, stored) == 0:
                    stored += 1
            assert stored > 6, stored
            for i in range(3000):
                value = bytes([1 + i % 2]) * 32
                result = pin(port, value, "moved")
                if result == SYS_E_FULL:
                    break
                assert result == 0, result
                last = value
            assert result == SYS_E_FULL
            roots = garden("roots")
            assert "activation was refused: -5" in garden("activate", rooted, check=False)
            assert garden("roots") == roots
            assert f"pin moved: {last.hex()}, not cached" in garden("binaries").splitlines()
            result = garden("collect")
            assert f"{stored + len(stale)} binaries deleted" in result, result
            listing = garden("binaries")
            assert all(row not in listing for row in stale)
            assert owned(store) == before - 2
            for turn in range(50):
                if push(port, 4096, 0xffff) == 0:
                    break
                time.sleep(0.1)
            assert turn < 49, "no room for a push after the collection"
        garden("halt")
        subprocess.run([build / "storeverify", disk], check=True, capture_output=True)
        print("A binary of 3 MiB was pushed in pieces, started, kept across a killed VM and "
              "collected with its Space. A root booted with a gateway of 2 MiB. A full "
              "device was collected.")
    finally:
        garden("halt", check=False)
        for extension in (".store.img", ".sock", ".pid", ".peer.sock", ".vault"):
            (build / (name + extension)).unlink(missing_ok=True)
