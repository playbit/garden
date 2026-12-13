#!/usr/bin/env python3
"""Exercise the source owner's rollback and init's collection on a nearly full store."""
from pathlib import Path
import re
import socket
import struct
import subprocess
import tempfile
import time
import uuid

root = Path(__file__).resolve().parents[1]
build = root / "_build"
name = "settle" + uuid.uuid4().hex[:8]
disk = build / (name + ".store.img")


def garden(op, *args, check=True):
    result = subprocess.run([build / "garden", op, "-n", name, *args], cwd=root,
                            capture_output=True, text=True, timeout=120)
    if check and result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    return result


def boot():
    garden("boot", "offscreen=1", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")


def run_pressure(digest):
    result = garden("start", "-w", "30", digest, "settleroom").stdout
    assert "exited with 0" in result, result


def missing_trial(gateway):
    # STAGE a valid line with uncached Bedrock and init hashes. A failed
    # trial must leave the last grant available to an unrelated writer.
    payload = bytes(64) + f"gateway={gateway}".encode().ljust(1024, b"\0")
    with socket.socket(socket.AF_UNIX) as port:
        port.settimeout(30)
        port.connect(str(build / (name + ".sock")))
        port.sendall(struct.pack("<II", 16, len(payload)) + payload)
        with port.makefile("rb") as reply:
            kind, size = struct.unpack("<II", reply.read(8))
            assert kind == 107  # DONE
            result = struct.unpack_from("<q", reply.read(size), 8)[0]
            assert result == -32, result  # INIT_E_NOBINARY


def write_pieces(directory, start):
    # Nearly the most text a tree holds, 3.9 MB: more than the two blocks
    # the pressure program leaves at the most, so its settlement is refused
    # wherever the fill ended.
    for i in range(98):
        text = str(start + i).zfill(5) * 8000
        (directory / f"piece{i}.g").write_text(f'fn part = "{text}"\n')


# A boot pair fills the disk before init has even formatted its cache.
# A listing must be able to refuse that write and leave the gateway alive.
with disk.open("xb") as f:
    f.truncate(256 << 20)
try:
    garden("boot", "offscreen=1", "service=0", "gateway=2", "_build/tests/settleroom.bin",
           "_build/tests/hello.bin", "_build/apps/gateway.g.bin")
    console = build / (name + ".console")
    for _ in range(300):
        if b"settleroom: full" in console.read_bytes():
            break
        time.sleep(0.1)
    else:
        raise AssertionError("the boot pair did not fill the disk")
    refused = garden("binaries", check=False)
    assert refused.returncode and "listing was refused: -5" in refused.stderr, refused
    garden("roots")
    garden("halt")
    subprocess.run([build / "storeverify", disk], check=True)
finally:
    garden("halt", check=False)
    disk.unlink(missing_ok=True)


with tempfile.TemporaryDirectory(dir=build) as temp:
    temp = Path(temp)
    source = temp / "src"
    source.mkdir()
    small = source / "test.g"
    small.write_text("fn anchor = 1\n")
    large = source / "large"
    large.mkdir()
    write_pieces(large, 0)
    with disk.open("xb") as f:
        f.truncate(256 << 20)
    try:
        boot()
        garden("src", "import", source)
        pins = {}
        for i in range(48):
            binary = temp / "binary"
            if i == 0:
                binary = build / "tests/settleroom.bin"
            else:
                binary.write_bytes(bytes([i + 1]) * (256 * 1024 - 128))
            line = garden("push", binary).stdout
            if i % 16 == 0:
                pins[f"keep{i}"] = re.search(r"[0-9a-f]{64}", line)[0]
        for label, digest in pins.items():
            garden("pin", label, digest)
        run_pressure(pins["keep0"])
        baseline = garden("src", "log", "main").stdout
        old_part = garden("src", "hash", "main", "large.piece0.part").stdout
        write_pieces(large, 100)
        for _ in range(2):
            refused = garden("src", "import", source, check=False)
            detail = refused.stderr + refused.stdout
            assert refused.returncode and "store refused write preparation (-5)" in detail, detail
            assert garden("src", "log", "main").stdout == baseline
            assert garden("src", "hash", "main", "large.piece0.part").stdout == old_part
        missing_trial(pins["keep0"])
        run_pressure(pins["keep0"])
        assert "45 binaries deleted" in garden("collect").stdout
        pins["after"] = pins["keep0"]
        garden("pin", "after", pins["after"])
        small.write_text("fn anchor = 2\n")
        garden("src", "import", source)
        garden("halt")
        boot()
        assert "fn anchor = 2" in garden("src", "show", "main", "test.anchor").stdout
        listing = garden("binaries").stdout
        pins["app/settleroom"] = pins["keep0"]
        assert "3 binaries, 5 pins" in listing, listing
        for label, digest in pins.items():
            assert f"pin {label}: {digest}" in listing.splitlines(), listing
        garden("halt")
        subprocess.run([build / "storeverify", disk], check=True)
        print("Source recovered its refused settlement. Collection, pins and the source retry survived reboot.")
    finally:
        garden("halt", check=False)
        disk.unlink(missing_ok=True)
