"""N3. Compare the two compiled pages of each revision, then edit and roll back."""
from contextlib import contextmanager
from hashlib import sha256
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
NATIVE = BUILD / "native"
sys.path.insert(0, str(ROOT / "tests"))
from desktop.recovery import cell_records, wait


def callers(directory, page):
    """Check the packed descriptor and reproduce cell/start.S's three absolute calls."""
    isa, base, limit, header, tag = struct.unpack("<4I18s", (NATIVE / "target.bin").read_bytes())
    assert page[:22] == tag + struct.pack("<I", isa)
    size = len(page) - header
    assert header == 67 and 0 < size <= limit and size % 4 == 0
    labels = []
    addresses = set()
    for i, name in enumerate(("memcmp", "memcpy", "memset")):
        symbol, addr = struct.unpack_from("<7sQ", page, 22 + 15 * i)
        assert symbol == name.encode() + b"\0" and addr not in addresses
        assert addr % 4 == 0 and base <= addr <= base + size - 4
        addresses.add(addr)
        labels.append(f".global {name}\n.set {name}, {addr}")
    digest = sha256(page).digest()
    labels.append(".byte " + ",".join(map(str, digest)))
    directory.mkdir()
    (directory / "cell-runtime.h").write_text("\n".join(labels) + "\n")
    subprocess.run(["gmake", "-s", "-f", "Makefile", "-f", "tests/compiler/runtime.mk",
                    "native-callers", f"NATIVE_DIR={directory}"], cwd=ROOT, check=True)
    apps = {app: (directory / f"{app}.bin").read_bytes() for app in ("runtime", "corpus", "watch")}
    assert all(data[24:56] == digest for data in apps.values())
    return apps


@contextmanager
def instance(profile):
    """Disposable Garden with no Source service, worker port or network."""
    name = "native" + uuid.uuid4().hex[:8]
    console = BUILD / (name + ".console")

    def garden(op, *args, ok=True):
        cmd = [BUILD / "garden", op, "-n", name, *args]
        r = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, timeout=90,
                           env=dict(os.environ, GARDEN_PROFILE=str(profile)))
        if (r.returncode == 0) != ok:
            print(console.read_text(errors="replace")[-2000:] if console.exists() else "")
            raise RuntimeError((cmd, r.stdout, r.stderr))
        return r.stdout + r.stderr

    def boot():
        garden("boot", "offscreen=1", "service=0", "network=0", "buildport=0",
               "gateway=0", "_build/apps/gateway.g.bin")

    def push(data):
        path = profile / "upload.bin"
        path.write_bytes(data)
        digest = sha256(data).hexdigest()
        assert digest in garden("push", path)
        return digest

    disk = profile / "disk.img"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    link = BUILD / (name + ".store.img")
    link.symlink_to(disk)
    try:
        boot()
        yield name, console, garden, boot, push
    finally:
        try:
            if (BUILD / (name + ".pid")).exists():
                garden("halt")
        finally:
            link.unlink(missing_ok=True)


def exercise(profile, variants):
    def observe(byte, witness=True):
        start = console.stat().st_size

        def seen():
            text = console.read_bytes()[start:].replace(b"\r", b"")
            return (text.count(f"edited {byte}\n".encode()) >= 2 and
                    (not witness or text.count(b"witness 103\n") >= 2))

        wait(seen, f"edited byte {byte}")
        return cell_records(name)

    with instance(profile) as (name, console, garden, boot, push):
        for (revision, compiler), (page, apps) in variants.items():
            push(page)
            for app, expected in (("runtime", b"runtime: shared code intact after the writer faulted"),
                                  ("corpus", f"native corpus passed {261 * 258 + 10000}\n".encode())):
                start = console.stat().st_size
                flags = ["discard"] if revision == "edited" and app == "corpus" else []
                result = garden("start", "-w", "60", push(apps[app]), app, *flags)
                trace = console.read_bytes()[start:].replace(b"\r", b"")
                assert "exited with 0" in result and expected in trace, (result, trace)
            print(revision, compiler, "RX, ABI, boundaries and 77,338 cases passed", flush=True)

        first = push(variants["stock", "native"][1]["watch"])
        page, apps = variants["edited", "native"]
        second = push(apps["watch"])
        assert first != second
        garden("start", first, "witness", "discard")
        garden("start", first, "edit")
        before = observe(103)

        def refuse(digest):
            broken = bytearray(apps["watch"])
            broken[24:56] = digest
            result = garden("start", push(broken), "edit", ok=False)
            assert "refused: -1" in result, result
            assert cell_records(name) == before

        # Recompute both digests so invalid headers reach runtime validation.
        for offset, field in ((22, b"bad"), (29, bytes(8)), (18, b"\xff" * 4)):
            malformed = bytearray(page)
            malformed[offset:offset + len(field)] = field
            refuse(bytes.fromhex(push(malformed)))
        refuse(sha256(page[:-1]).digest())
        previous = before["edit"]
        for binary, byte in ((second, 71), (first, 103), (second, 71)):
            garden("start", binary, "edit")
            after = observe(byte)
            assert after["edit"] != previous and after["witness"] == before["witness"]
            previous = after["edit"]
        garden("halt")
        boot()
        garden("collect")
        listing = garden("binaries")
        assert sha256(page).hexdigest() in listing and f"pin app/edit: {second}" in listing
        garden("start", second, "edit")
        observe(71, witness=False)
        print("Witness 103, edit 103 → 71 → 103 → 71, invalid pairs refused, offline 71", flush=True)


def main():
    with tempfile.TemporaryDirectory(dir=NATIVE) as tmp:
        profile = Path(tmp)
        variants = {}
        for revision in ("stock", "edited"):
            for compiler in ("control", "native"):
                page = (NATIVE / revision / f"{compiler}.bin").read_bytes()
                apps = callers(profile / f"{revision}-{compiler}", page)
                variants[revision, compiler] = page, apps
        exercise(profile, variants)


if __name__ == "__main__":
    main()
