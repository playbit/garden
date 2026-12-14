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


def boot_full():
    # Fill another Space before init's first cache lookup.
    garden("boot", "offscreen=1", "service=0", "gateway=2", "_build/tests/settleroom.bin",
           "_build/tests/hello.bin", "_build/apps/gateway.g.bin")
    console = build / (name + ".console")
    for _ in range(300):
        if b"settleroom: full" in console.read_bytes():
            break
        time.sleep(0.1)
    else:
        raise AssertionError("the boot pair did not fill the disk")


# A listing that needs to format the cache can refuse and leave the gateway alive.
with disk.open("xb") as f:
    f.truncate(256 << 20)
try:
    boot_full()
    refused = garden("binaries", check=False)
    assert refused.returncode and "listing was refused: -5" in refused.stderr, refused
    garden("roots")
    garden("halt")
    subprocess.run([build / "storeverify", disk], check=True)
finally:
    garden("halt", check=False)
    disk.unlink(missing_ok=True)


# Persist the label's heap and pin. With both candidates cached, an
# unchanged pin still works on a full device. Refuse a changed one before
# stopping the waiting cell, even though the cache is below both caps.
with disk.open("xb") as f:
    f.truncate(256 << 20)
try:
    boot()
    counter, wait = [re.search(r"[0-9a-f]{64}", garden("push", build / "tests" / file).stdout)[0]
                     for file in ("counter.bin", "wait.bin")]
    garden("start", "-w", "30", counter, "incumbent")
    garden("start", wait, "incumbent")
    garden("halt")
    boot_full()
    garden("start", wait, "incumbent")
    before = re.search(r"cell [0-9]+: incumbent, waiting, [0-9]+ exits", garden("cells").stdout)[0]
    refused = garden("start", counter, "incumbent", check=False)
    assert refused.returncode and "start was refused (-5)" in refused.stderr, refused
    assert before in garden("cells").stdout
    assert f"pin app/incumbent: {wait}" in garden("binaries").stdout
    garden("halt")
    subprocess.run([build / "storeverify", disk], check=True)
finally:
    garden("halt", check=False)
    disk.unlink(missing_ok=True)


# Move the index frontier beyond the 512 pages in block zero, then
# leave just the metadata grant. Neither a failed pin nor a deferred
# delete can keep it from the next writer. Retry after reclamation.
with disk.open("xb") as f:
    f.truncate(256 << 20)
try:
    boot()
    pressure, other = [re.search(r"[0-9a-f]{64}", garden("push", build / "tests" / file).stdout)[0]
                       for file in ("settleroom.bin", "counter.bin")]
    garden("pin", "app/settleroom", pressure)
    with socket.socket(socket.AF_UNIX) as port:
        port.settimeout(30)
        port.connect(str(build / (name + ".sock")))
        with port.makefile("rb") as reply:
            for i in range(544):
                payload = bytes.fromhex(other if i % 2 else pressure) + b"churn".ljust(248, b"\0")
                port.sendall(struct.pack("<II", 12, len(payload)) + payload)  # PIN
                kind, size = struct.unpack("<II", reply.read(8))
                assert kind == 107 and struct.unpack_from("<q", reply.read(size), 8)[0] == 0
    garden("halt")
    boot()
    run_pressure(pressure)
    for pending in (False, True):
        if pending:
            garden("unpin", "churn")
        refused = garden("pin", "retry", other, check=False)
        assert refused.returncode and "pin was refused (-5)" in refused.stderr, refused
        listing = garden("binaries").stdout
        assert "pin retry:" not in listing and ("pin churn:" in listing) == (not pending), listing
    run_pressure(pressure)
    garden("pin", "retry", other)
    garden("halt")
    boot()
    listing = garden("binaries").stdout
    assert f"pin retry: {other}" in listing and "pin churn:" not in listing, listing
    garden("halt")
    subprocess.run([build / "storeverify", disk], check=True)
finally:
    garden("halt", check=False)
    disk.unlink(missing_ok=True)


# Commit a single large binary under two names before exhausting the
# device. Only the last unpin makes the Space available for collection.
with disk.open("xb") as f:
    f.truncate(256 << 20)
try:
    boot()
    with tempfile.NamedTemporaryFile(dir=build) as binary:
        binary.write(b"x" * (8 << 20))
        binary.flush()
        digest = re.search(r"[0-9a-f]{64}", garden("push", binary.name).stdout)[0]
    for label in ("first", "last"):
        garden("pin", label, digest)
    garden("halt")
    boot_full()
    assert "1 binaries, 2 pins" in garden("binaries").stdout
    garden("unpin", "first")
    garden("collect", check=False)
    listing = garden("binaries").stdout
    assert digest in listing and "pinned as last" in listing, listing
    garden("unpin", "last")
    assert "1 binaries deleted" in garden("collect").stdout
    garden("halt")
    boot()
    assert "0 binaries, 0 pins" in garden("binaries").stdout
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
        missing = garden("unpin", "absent", check=False)
        assert missing.returncode and "no pin named absent" in missing.stderr, missing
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
