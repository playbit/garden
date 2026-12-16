#!/usr/bin/env python3
"""Round-trip an exported tree with a personal app and interrupt a multi-record import."""
import hashlib
import json
import re
import shutil
import socket
import struct
import subprocess
import tempfile
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
RECORD_TEXT = (1 << 20) - 1376  # cell/source.h, SOURCE_TEXT_MAX
IMPORT_MAX = 16 << 20  # lang/mirror_format.h, SOURCE_IMPORT_MAX


def send_piece(port, reply, offset, total, digest, data):
    # AGENT_SOURCE / SOURCE_IMPORT with SOURCE_CHUNK, in the mirror session.
    part = struct.pack("<II32s", offset, total, digest) + data
    request = struct.pack("<4I32s72s72s592s592s", 9, 8, len(part), 0, b"", b"mirror", b"", b"", b"")
    port.sendall(struct.pack("<II", 22, len(request) + len(part)) + request + part)
    while True:
        kind, size = struct.unpack("<II", reply.read(8))
        body = reply.read(size)
        assert len(body) == size
        if kind == 107:  # AGENT_DONE
            return struct.unpack_from("<q", body, 8)[0]


def import_while(name, directory, pause_op, other_import, *, mcp=False, session=None):
    # Forward a real CLI connection, running the other import just before
    # forwarding the selected graph operation to the instance.
    alias = name + "hold"
    path = BUILD / (alias + ".sock")
    try:
        with socket.socket(socket.AF_UNIX) as listener, ThreadPoolExecutor(2) as jobs:
            listener.bind(str(path))
            listener.listen(1)
            listener.settimeout(60)
            args = [BUILD / "garden", "src", "-n", alias, "import", directory]
            if session:
                args.insert(-1, session)
            request = None
            if mcp:
                args = [BUILD / "garden", "mcp"]
                request = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
                    "name": "garden_src", "arguments": {"operation": "import", "instance": alias,
                                                       "args": [str(directory)]}}}) + "\n"
            command = jobs.submit(subprocess.run, args, input=request, text=True, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=120)
            with listener.accept()[0] as client, socket.socket(socket.AF_UNIX) as server:
                server.connect(str(BUILD / (name + ".sock")))
                server.settimeout(60)
                client.settimeout(60)

                def replies():
                    while data := server.recv(65536):
                        client.sendall(data)

                relay = jobs.submit(replies)
                paused = False
                skip_first = session is not None  # intervene on the second chunk
                with client.makefile("rb") as requests:
                    while header := requests.read(8):
                        kind, size = struct.unpack("<II", header)
                        body = requests.read(size)
                        assert len(body) == size
                        if not paused and kind == 22 and struct.unpack_from("<I", body)[0] == pause_op:
                            if skip_first:
                                skip_first = False
                            else:
                                other_import()
                                paused = True
                        server.sendall(header + body)
                server.shutdown(socket.SHUT_WR)
                relay.result(timeout=10)
                assert paused
            return command.result()
    finally:
        path.unlink(missing_ok=True)


def overlapping_imports(name, garden, first, second):
    original = (first / ".base").read_bytes()
    (first / "alice.g").write_text("fn value = 1\n")
    (second / "bob.g").write_text("fn value = 2\n")

    def import_second():
        garden("src", "import", second)

    a = import_while(name, first, 10, import_second)  # SOURCE_COMMIT
    assert a.returncode != 0 and "changed after import" in a.stdout, a.stdout
    assert (first / "alice.g").exists() and not (first / "bob.g").exists()
    assert (first / ".base").read_bytes() == original
    assert (second / "bob.g").exists() and not (second / "alice.g").exists()

    (second / "late.g").write_text("fn value = 3\n")
    a = import_while(name, first, 20, import_second)  # SOURCE_EXPORT
    assert a.returncode == 0, a.stdout
    assert (first / "alice.g").exists() and (first / "bob.g").exists()
    assert not (first / "late.g").exists() and (second / "late.g").exists()
    assert (first / ".base").read_bytes() != (second / ".base").read_bytes()
    assert "fn value" in garden("src", "show", "main", "late.value")
    print("An overlapping commit preserved the rejected directory. A later ref advance preserved the accepted revision.")

    (first / "early.g").write_text("fn value = 4\n")
    newer = first / "newer.g"
    accepted_base = None

    def update_same_directory():
        nonlocal accepted_base
        newer.write_text("fn value = 5\n")
        garden("src", "import", first)
        accepted_base = (first / ".base").read_bytes()

    a = import_while(name, first, 20, update_same_directory)
    assert a.returncode != 0 and "changed during import" in a.stdout, a.stdout
    assert newer.read_text() == "fn value = 5\n" and (first / ".base").read_bytes() == accepted_base
    assert "fn value" in garden("src", "show", "main", "newer.value")

    # A person can also edit a file while the CLI waits without advancing .base.
    (first / "early.g").write_text("fn value = 6\n")
    a = import_while(name, first, 20, lambda: newer.write_text("fn value = 7\n"))
    assert a.returncode != 0 and "changed during import" in a.stdout, a.stdout
    assert newer.read_text() == "fn value = 7\n" and (first / ".base").read_bytes() == accepted_base
    print("Overlapping imports of one directory kept its newer commit, and a later uncommitted edit survived writeback.")

    # The commit also needs to be visible to MCP callers when rereading the files fails.
    a = import_while(name, first, 20, lambda: (first / "Drafts").mkdir(), mcp=True)
    result = json.loads(a.stdout)["result"]
    detail = result["content"][0]["text"]
    committed = re.search(r"import committed ([0-9a-f]{64})", detail)
    assert result["isError"] and "a namespace is a lower word" in detail and committed, detail
    assert committed[1] in garden("src", "log", "main").splitlines()[0]
    assert newer.read_text() == "fn value = 7\n" and (first / ".base").read_bytes() == accepted_base
    print("The MCP error named the accepted commit and the invalid local namespace.")


def namespace_swap(garden, directory):
    for name, value in [("left", 11), ("right", 22)]:
        child = directory / name / "nested.g"
        child.parent.mkdir(parents=True)
        child.write_text(f"fn value -> int = {value}\n")
    (directory / "client.g").write_text(
        "fn first -> int = left.nested.value ()\nfn second -> int = right.nested.value ()\n"
        "fn main = { assert (first ()) == 11; assert (second ()) == 22 }\n")
    garden("src", "import", directory)
    garden("src", "open", "main", "swap")
    for old, new in [("left", "holding"), ("right", "left"), ("holding", "right")]:
        garden("src", "move", "swap", old, new)
    for caller, target in [("first", "right"), ("second", "left")]:
        shown = garden("src", "show", "swap", "client." + caller)
        assert f"fn {target}.nested.value -> int" in shown, shown
    result = garden("run", "-w", "12", "client.main", "swap")
    assert re.search(r"^garden: cell \d+ \(.*\) exited with 0$", result, re.M), result
    garden("src", "abort", "swap")


def main():
    name = "mirror" + uuid.uuid4().hex[:8]

    def garden(op, *args):
        return subprocess.check_output([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                                       text=True, stderr=subprocess.STDOUT, timeout=120)

    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        source = Path(temp) / "src"
        shutil.copytree(ROOT / "src", source, ignore=shutil.ignore_patterns(".base"))
        garden("boot", "offscreen=1", "service=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        try:
            namespace_swap(garden, Path(temp) / "swap")
            garden("src", "import", source)
            garden("src", "export", "main", source)
            personal = source / "local/demo.g"
            personal.parent.mkdir(exist_ok=True)
            shutil.copyfile(source / "tests/hello.g", personal)
            framed = sum(8 + (len(p.relative_to(source).as_posix().encode()) + p.stat().st_size + 7) // 8 * 8
                         for p in source.rglob("*.g"))
            if framed <= RECORD_TEXT:
                # Keep exercising multiple records if the bundled source gets smaller.
                (personal.parent / "padding.g").write_text("-- " + "x" * (RECORD_TEXT - framed) + "\nfn value = 1\n")
            garden("src", "import", source)
            exported = Path(temp) / "export"
            garden("src", "export", "main", exported)
            assert (exported / "local/demo.g").read_bytes() == personal.read_bytes()
            assert "fn main" in garden("src", "show", "main", "local.demo.main")
            # On a case-insensitive volume an entry spelled otherwise is the
            # person's: an export refuses to write through it.
            clash = Path(temp) / "clash"
            (clash / "LOCAL").mkdir(parents=True)
            if (clash / "local").exists():
                r = subprocess.run([BUILD / "garden", "src", "-n", name, "export", "main", clash], cwd=ROOT,
                                   capture_output=True, text=True, timeout=120)
                assert r.returncode and "different spelling" in r.stdout + r.stderr, r
                assert [p.name for p in clash.iterdir()] == ["LOCAL"] and not any((clash / "LOCAL").iterdir())

            before = garden("src", "diff", "main", "mirror")
            total = RECORD_TEXT + 1
            digest = hashlib.sha256(bytes(total)).digest()
            with socket.socket(socket.AF_UNIX) as port:
                port.settimeout(30)
                port.connect(str(BUILD / (name + ".sock")))
                with port.makefile("rb") as reply:
                    def piece(offset, size, hash_, data):
                        return send_piece(port, reply, offset, size, hash_, data)

                    assert piece(0, total, digest, b"x" * 12) == 4
                    assert piece(11, total, digest, b"x") < 0  # overlapping prefix
                    assert piece(12, total, bytes(32), b"x") < 0  # different transfer
                    assert piece(0, IMPORT_MAX + 1, digest, b"x") < 0
                    assert piece(12, total, digest, bytes(total - 12 - 128)) == 4
                    assert piece(total - 128, total, digest, bytes(128)) < 0  # wrong checksum
                    assert piece(total - 128, total, digest, bytes(128)) < 0  # retired transfer
            assert garden("src", "diff", "main", "mirror") == before
            assert "nothing changed" in garden("src", "import", source)
            garden("src", "open", "main", "incoming")
            assert "unchanged " in garden("src", "import", "incoming", source)

            def edit():
                garden("src", "delete", "incoming", "local.demo.main")

            # Change the draft during a multi-record SOURCE_IMPORT.
            refused = import_while(name, source, 9, edit, session="incoming")
            assert refused.returncode == 2 and "no longer matches" in refused.stdout, refused
            assert garden("src", "hash", "incoming") != garden("src", "hash", "main")
            garden("src", "abort", "incoming")
            overlapping_imports(name, garden, source, exported)
            print("The personal app round-tripped. Interrupted and corrupt transfers left the mirror intact.")
        finally:
            garden("halt")
            (BUILD / (name + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
