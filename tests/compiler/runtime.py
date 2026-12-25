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
sys.path.append(str(ROOT / "tests"))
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
                assert "exited with 0" in result, result
                # The exit reply can arrive before console output has drained.
                wait(lambda: expected in console.read_bytes()[start:].replace(b"\r", b""),
                     f"{revision} {compiler} {app} output {expected!r}")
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


def source_pages():
    # The C exporter builds the scanner and the control pages. The two
    # running scanners receive only immutable sources and target bytes.
    import lex
    import snapshot
    import test

    subprocess.run(["gmake", test.BUILD / "snapshot"], check=True)
    targets = {"native": (NATIVE / "target.bin").read_bytes(),
               "web": (BUILD / "web/native/target.bin").read_bytes()}

    def request(text):
        root, data, _, _ = snapshot.runtime_fixture(text)
        return struct.pack("<I", 0xfffffff9) + root + data

    cases = {"stock": request(test.STOCK), "edited": request(test.EDITED)}
    # Leave the first byte to a separate store. The bulk loop must
    # count from the incoming index, including when the slice is empty.
    split = request(test.STOCK.replace(
        "for i in 0..dst.len { dst[i] = value }",
        "for i in 1..dst.len { dst[i] = value }; if dst.len > 0 then dst[0] = value"))
    scaled = request("const pair int = 2\n" + test.STOCK.replace("else 1 }", "else 0.5pair }"))
    bad_unit = request("const pair byte = 2\nconst bad int = 1pair\n" + test.STOCK.replace("else 1 }", "else 1bad }"))
    signed = request(test.STOCK.replace("-1 else", "-(-(-1)) else"))
    # Check the nominal body with its declared types. The exported ABI
    # uses the underlying slice and integer representations.
    aliases = "type Bytes = slice byte\ntype Order = int\n" + test.STOCK.replace(
        "x str, y str -> int", "x Bytes, y Bytes -> Order")
    named = request(aliases)
    with tempfile.TemporaryDirectory() as tmp:
        assert test.export(Path(tmp), aliases)
    wrong = request(test.STOCK.replace(test.COPY, "fn memcpy = { }"))
    unsupported = request(test.STOCK.replace("src[i]", "src[i + 1]"))
    wide = request("const max u64 = 18446744073709551615\n" + test.STOCK.replace("x[i] < y[i]", "1max > 0"))
    typed = request(test.STOCK.replace("then -1 else 1", "then -1 else load int x 0"))
    # A minus no longer implies a numeric token. The literal parser
    # previously interpreted the loop variable i as the digit 18.
    negate = request(test.STOCK.replace("-1 else", "-i else"))
    # A discarded expression must not replace a pending operand. Use
    # the same branch shape on both sides so the pages must be identical.
    def guarded(body):
        return request(test.STOCK.replace(test.COPY,
            "fn memcpy dst view byte, src str = { if dst.len != 0 then " + body + " }"))

    statements = [
        ("dst[{ dst[0]; src; 0 }] = src[0]", "dst[{ dst[0]; 0 }] = src[0]"),
        ("dst[{ 9; src; 0 }] = src[0]", "dst[0] = src[0]"),
        ("dst[0] = if 0 == { 1; 1 } then 1 else 2", "dst[0] = if 0 == 1 then 1 else 2"),
        ("dst[{ if true then 1 else 2; 0 }] = src[0]", "dst[{ if true then { } else { }; 0 }] = src[0]"),
        ("dst[{ for _ in 0..1 { 9 }; 0 }] = src[0]", "dst[{ for _ in 0..1 { }; 0 }] = src[0]"),
    ]
    pairs = [(guarded(left), guarded(right)) for left, right in statements]
    # The order is observable, so compare with explicit assignments
    # instead of relying on the old runtime exporter as an oracle.
    def ordered(body):
        return request(test.STOCK.replace(
            test.COPY, "fn memcpy dst view byte, src str = { if dst.len >= 2 then " + body + " }"))

    index_first = ordered("dst[1] = ({ dst[0] = 7; src })[{ dst[0] = 9; 0 }]")
    # Use the parameter as the stored byte in both controls so its
    # computation does not move relative to either observable write.
    def fill(body):
        line = next(line for line in test.STOCK.splitlines() if line.startswith("fn memset "))
        return request(test.STOCK.replace(line,
            "fn memset dst view byte, value byte = { if dst.len >= 2 then " + body + " }"))

    rhs_first = fill("dst[{ dst[0] = 7; 1 }] = { dst[0] = 9; value }")
    explicit_rhs = fill("{ dst[0] = 9; dst[0] = 7; dst[1] = value }")
    explicit = ordered("{ dst[0] = 9; dst[0] = 7; dst[1] = src[0] }")
    reversed_order = ordered("{ dst[0] = 7; dst[0] = 9; dst[1] = src[0] }")
    pages = {}

    def check(peer):
        target = targets["native"]
        assert test.exchange(peer, scaled + target, 4096 + 67) == test.exchange(peer, cases["stock"] + target, 4096 + 67)
        test.exchange(peer, bad_unit + target, 0, "invalid runtime constant")
        test.exchange(peer, wrong + target, 0, "invalid runtime signature")
        test.exchange(peer, unsupported + target, 0, "unsupported runtime arithmetic")
        for profile in targets.values():
            test.exchange(peer, wide + profile, 0, "invalid runtime literal")
        test.exchange(peer, typed + target, 0, "unsupported runtime expression")
        test.exchange(peer, negate + target, 0, "unsupported runtime negation")
        test.exchange(peer, cases["stock"] + bytes(34), 0, "invalid runtime target")
        for equivalent in (signed, named):
            assert test.exchange(peer, equivalent + target, 4096 + 67) == (NATIVE / "stock/native.bin").read_bytes()
        expected = test.exchange(peer, explicit + target, 4096 + 67)
        assert test.exchange(peer, reversed_order + target, 4096 + 67) != expected
        assert test.exchange(peer, index_first + target, 4096 + 67) == expected
        assert test.exchange(peer, rhs_first + target, 4096 + 67) == test.exchange(
            peer, explicit_rhs + target, 4096 + 67)
        for i, (left, right) in enumerate(pairs):
            actual = test.exchange(peer, left + target, 4096 + 67)
            assert actual == test.exchange(peer, right + target, 4096 + 67), statements[i]
        page = test.exchange(peer, split + target, 4096 + 67)
        assert page != (NATIVE / "stock/native.bin").read_bytes()
        assert pages.get("split", page) == page
        pages["split"] = page
        for revision, source in cases.items():
            for profile, target in targets.items():
                page = test.exchange(peer, source + target, 4096 + 67)
                assert page == (NATIVE / revision / f"{profile}.bin").read_bytes(), (revision, profile)
                if profile == "native":
                    pages[revision] = page
                print(revision, profile, len(page), "source bytes matched", sha256(page).hexdigest())

    lex.main(check)
    return pages


def main():
    pages = source_pages()
    with tempfile.TemporaryDirectory(dir=NATIVE) as tmp:
        profile = Path(tmp)
        variants = {}
        for revision in ("stock", "edited"):
            for compiler in ("control", "native"):
                page = pages[revision] if compiler == "native" else (NATIVE / revision / "control.bin").read_bytes()
                apps = callers(profile / f"{revision}-{compiler}", page)
                variants[revision, compiler] = page, apps
        variants["split", "native"] = pages["split"], callers(profile / "split", pages["split"])
        exercise(profile, variants)


if __name__ == "__main__":
    main()
