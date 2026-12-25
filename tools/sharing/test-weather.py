#!/usr/bin/env python3
"""M12–13. Transfer display.main and display to separate cold stores, then run both offline."""
from contextlib import contextmanager
from hashlib import sha256
import importlib
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import tempfile
import uuid

pong = importlib.import_module("test-pong")
garden, src, build = pong.garden, pong.src, pong.BUILD
sys.path.insert(0, str(pong.REPO / "tools"))
from blobid import base58, blob_id

ICON = b'<svg xmlns="http://www.w3.org/2000/svg"><circle r="3"/></svg>\n'
DISPLAY = """-- Weather station

-- The station number
const FOO int = 123

const ICON str = blob "./display/icon.svg"

-- Also available with the namespace

fn unused -> int = 19

fn main = exit (lib.read FOO + int ICON[51])
"""


@contextmanager
def instance(name, origin=None):
    fs = origin.relative_to(pong.REPO) if origin else "_build/apps/fs.g.bin"
    garden("boot", name, "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "fs=2", *(["peer=1"] if origin else []), "_build/apps/gateway.g.bin", "_build/apps/source.bin", fs)
    try:
        yield
    finally:
        garden("halt", name)


def frames(source, target):
    """Relay the actual byte link, returning each unescaped v2 message."""
    pending = bytearray()
    while True:
        chunk = source.recv(8192)
        assert chunk, "peer closed before END"
        target.sendall(chunk)
        pending.extend(chunk)
        while 0xc0 in pending:
            end = pending.index(0xc0)
            body = bytes(pending[:end])
            del pending[:end+1]
            if body:
                data = body.replace(b"\xdb\xdc", b"\xc0").replace(b"\xdb\xdd", b"\xdb")
                assert len(data) - 2 == int.from_bytes(data[:2], "little") and data[2] == 2
                yield data[3], data[12:]


def receive(author, recipient, root, inventory, main, library):
    # Both recipients start with no shared objects. This fixture fits one OFFER.
    with socket.socket(socket.AF_UNIX) as a, socket.socket(socket.AF_UNIX) as b:
        for peer, name in ((a, author), (b, recipient)):
            peer.settimeout(20)
            peer.connect(str(build / (name + ".peer.sock")))
        requests, replies = frames(b, a), frames(a, b)
        assert src(recipient, "add", root) == "fetching"
        assert next(requests) == (1, bytes.fromhex(root))
        assert next(replies) == (7, blob_id(ICON))
        kind, offer = next(replies)
        assert kind == 2 and struct.unpack_from("<II", offer) == (len(inventory), 0)
        offered = [(h.hex(), n) for h, n in struct.iter_unpack("<32sI", offer[8:])]
        assert dict(offered) == inventory and offered[0][0] == root
        kind, want = next(requests)
        assert kind == 3 and int.from_bytes(want, "little") == (1 << len(inventory)) - 1
        pack = bytearray()
        for kind, body in replies:
            if kind == 5:
                break
            assert kind == 4
            pack.extend(body)
    # Hash every PACK record. Account for every byte as either one expected
    # singleton and its text, or the one ordered namespace object.
    objects = {}
    for digest, size in offered:
        assert struct.unpack_from("<I", pack)[0] == size
        record = bytes(pack[4:4 + size])
        assert sha256(record).hexdigest() == digest
        objects[digest] = record
        del pack[:4 + size]
    assert not pack
    names = {}
    text = set()
    for h, record in objects.items():
        if record.startswith(b"\x04\x01\0\0\0"):
            name, rest = record[5:].split(b"\0", 1)
            names[name.decode()] = h
            text.add(rest[:32].hex())
    expected = {"display.main", "display.FOO", "display.ICON", "lib.read"}
    extra = set()
    if root != main:
        assert objects[root][0] == 2
        expected.add("display.unused")
        extra.add(root)
    assert set(names) == expected and names["lib.read"] == library and names["display.main"] == main
    assert text == {h for h, record in objects.items() if record[0] == 1}
    assert set(objects) == text | set(names.values()) | extra
    line = pong.status(recipient, root, "installed", len(objects), sum(inventory.values()))
    print(root, line, sorted(names), base58(blob_id(ICON)), flush=True)


def share(directory, author, recipients):
    (directory / "display").mkdir()
    icon = directory / "display/icon.svg"
    icon.write_bytes(ICON)
    (directory / "display.g").write_text(DISPLAY)
    (directory / "private.g").write_text("fn secret -> int = 17\n")
    # The isolated test origin already retains this icon. Neither the
    # stock catalog nor the offline filesystem binary carries its bytes.
    origin = directory / "origin"
    subprocess.run([sys.executable, pong.REPO / "tests/installed-blobs/build.py",
                    "--whole", origin, icon], check=True)
    fs = origin / "fs.g.bin"
    roots = []
    with instance(author, fs):
        src(author, "open", "main", "library")
        src(author, "put", "library", "lib", text="fn read n int -> int = n + 1\n")
        library = src(author, "hash", "library", "lib.read").split()[0]
        (directory / "bindings").write_text(f"G1\nlib.read {library}\n")
        for recipient, entry in zip(recipients, ("display.main", "display")):
            report = src(author, "derive", entry, directory, "display.g", "display/icon.svg", "private.g")
            root = report.split()[0]
            assert re.findall(r"^blob (\S+)$", report, re.M) == [base58(blob_id(ICON))], report
            inventory = {h: int(n) for h, n in re.findall(r"^object (\w+) (\d+)$", report, re.M)}
            assert len(inventory) == (8 if entry == "display.main" else 11), report
            roots.append(root)
            refused = garden("src", author, "publish", root, check=False)
            assert refused.returncode and "--export-public" in refused.stderr
            src(author, "publish", root, "--export-public")
            with instance(recipient, fs):
                src(recipient, "open", "main", "mine")
                src(recipient, "put", "mine", "display", text="fn main = exit 7\n")
                src(recipient, "commit", "mine", "Local Weather")
                receive(author, recipient, root, inventory, roots[0], library)
            log = (build / (recipient + ".console")).read_text()
            reads = re.findall(r"installed origin (\w+) (\d+)", log)
            # The range probe reads the descriptor, then the v1 fetch
            # reads that same descriptor followed by the whole body.
            descriptor = (blob_id(ICON).hex(), "64")
            assert reads == [descriptor, descriptor, (sha256(ICON).hexdigest(), str(len(ICON)))], reads
    return roots


def cold(directory, name, fresh):
    # Each captured value is an immutable set of byte strings. A normal
    # file save creates the next input without touching Source.
    directory.mkdir()
    (directory / "display").mkdir()
    paths = ["display.g", "private.g", "display/icon.svg"]
    display, private, icon = [directory / path for path in paths]
    binding = directory / "bindings"
    icon.write_bytes(ICON)
    private.write_text("fn secret -> int = 7\n")
    original = DISPLAY + "\ntype Q = rec n opt link P, v int\ntype P = rec n opt link Q, v int\n"
    display.write_text(original)

    def derive(target, failure=None, revision=None):
        before = {p: p.read_bytes() for p in [display, icon, binding, private]}
        pin = ["--revision", revision] if revision else []
        answer = garden("src", name, "derive", target, directory, *pin, *paths, check=False)
        assert all(p.read_bytes() == data for p, data in before.items())
        if failure:
            assert answer.returncode and failure in answer.stderr and not answer.stdout, answer
            return answer.stderr
        assert not answer.returncode, answer
        return answer.stdout

    def run(root, code):
        output = garden("run", name, "-w", "15", root).stdout
        assert re.search(rf"exited with {code}\b", output), output
        print(name, output.strip(), flush=True)

    def members(root):
        listing = src(name, "list", "--pin", root, "display")
        return {word: digest for digest, word in re.findall(
            r"^([a-f0-9]{64}) (?:const|fn|type) (\w+)", listing, re.M)}

    def incomplete():
        display.write_text(original + "\nfn unfinished = {\n")
        error = derive("display.main", "display.unfinished")
        display.write_text(original)
        return error

    def bind():
        src(name, "open", "main", "lib")
        src(name, "put", "lib", "lib", text="fn read n int -> int = n + 1\n")
        return src(name, "hash", "lib", "lib.read").split()[0]

    with instance(name):
        library = bind()
        binding.write_text(f"G1\nlib.read {library}\n")
        src(name, "put", "lib", "lib", text="fn twice n int -> int = read (read n)\n")
        twice = src(name, "hash", "lib", "lib.twice").split()[0]
        src(name, "put", "lib", "lib", text="fn read n int -> int = n + 9\n")
        src(name, "commit", "lib", "New library")
        before = src(name, "sessions"), src(name, "log", "main")
        error = incomplete()
        old = derive("display.main")
        revision = old.split()[2]
        old_ns = derive("display", revision=revision)
        h, n = old.split()[0], old_ns.split()[0]
        ids = members(n)
        assert ids["main"] == h and ids["Q"] != ids["P"], ids
        # Two exact imports sharing read must resolve together. An unused
        # binding changes the input digest but cannot enlarge either pin.
        binding.write_text(f"G1\nlib.twice {twice}\nlib.read {library}\n")
        combined = derive("display")
        assert combined.split()[2] != revision
        assert combined.replace(combined.split()[2], revision) == old_ns
        binding.write_text(f"G1\nlib.read {library}\n")
        display.write_text(original.replace("lib.read FOO + int ICON[51]", '"broken"'))
        derive("display.main", "display.main")
        display.write_text(original)
        # A second text editor can change just the SVG. Check unrelated
        # source identities, then a code edit with the new artwork.
        icon.write_bytes(ICON.replace(b'r="3"', b'r="4"'))
        derive("display.main", "revision mismatch", revision)
        new_ns = derive("display").split()[0]
        changed = members(new_ns)
        assert {k for k in ids if changed[k] != ids[k]} == {"ICON", "main"}, changed
        new = derive("display.main").split()[0]
        assert new == changed["main"]
        display.write_text(original.replace("123", "120"))
        edited = derive("display.main").split()[0]
        run(edited, 121 + icon.read_bytes()[51])
        run(new, 124 + icon.read_bytes()[51])
        run(h, 124 + ICON[51])
        display.write_text(original.replace("./display/icon.svg", base58(blob_id(ICON))))
        assert derive("display.main").split()[0] == h
        display.write_text(original.replace("./display/icon.svg", base58(blob_id(b"absent"))))
        derive("display.main", "local blobs")
        display.write_text(original.replace("display/icon.svg", "missing.svg"))
        derive("display.main", "file available")
        display.write_text(original)
        binding.write_text("G1\n")
        derive("display.main", "display.main")
        binding.write_text(f"G1\nlib.read {'0' * 64}\n")
        derive("display.main", "unavailable")
        binding.write_text(f"G1\nlib.other {library}\n")
        derive("display.main", "does not match")
        binding.write_text(f"G1\nlib.read {library}\n")
        icon.write_bytes(ICON)
        assert before == (src(name, "sessions"), src(name, "log", "main"))
        for root in [h, n, new_ns, new, edited]:
            src(name, "drop", root)
        removed = src(name, "collect")
        assert int(removed.split()[0]) > 0, removed
        print("cold setup", removed, flush=True)

    for name in (name, fresh):
        with instance(name):
            if name == fresh:
                assert bind() == library
            assert src(name, "status", h).startswith("absent ")
            # A failed Add with no provider cannot mask a later local pin.
            failed = garden("src", name, "add", h, check=False)
            assert failed.returncode and src(name, "status", h).startswith("failed ")
            assert incomplete() == error
            assert derive("display.main", revision=revision) == old
            assert src(name, "status", h).startswith("installed ")
            assert derive("display", revision=revision) == old_ns
            assert members(n) == ids
            run(h, 124 + ICON[51])
            print(name, "reconstructed exact source, recursive members, artwork and diagnostics", flush=True)


def main():
    tag = uuid.uuid4().hex[:7]
    author, first, second = ["w" + letter + tag for letter in "abc"]
    cold_name, fresh = "wd" + tag, "we" + tag
    try:
        with tempfile.TemporaryDirectory(dir=build) as tmp:
            cold(Path(tmp) / "Weather station", cold_name, fresh)
            main_hash, namespace = share(Path(tmp), author, (first, second))
        # The author, project, origin and peer link are all gone. Neither
        # receiver has built the program yet.
        for recipient, root in ((first, main_hash), (second, namespace)):
            with instance(recipient):
                assert src(recipient, "collect") == "0 cached objects collected"
                listing = src(recipient, "list", "--pin", root, "display")
                assert "The station number" in listing and main_hash in listing, listing
                if root == namespace:
                    entries = ["Weather station", "FOO", "ICON", "Also available", "fn unused", "fn main"]
                    positions = [listing.index(entry) for entry in entries]
                    assert positions == sorted(positions), listing
                    assert src(recipient, "add", main_hash) == "installed locally"
                else:
                    assert "unused" not in listing and "Also available" not in listing, listing
                assert garden("blob", recipient, "read", base58(blob_id(ICON))).stdout.encode() == ICON
                for program, code in ((main_hash, 123 + 1 + ICON[51]), ("display.main", 7)):
                    output = garden("run", recipient, "-w", "15", program).stdout
                    assert re.search(rf"exited with {code}\b", output), output
                    print(recipient, output.strip(), flush=True)
    finally:
        for name in (author, first, second, cold_name, fresh):
            (build / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
