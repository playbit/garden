#!/usr/bin/env python3
"""Check sourceof with the host compiler and optionally the guest build cache."""
import argparse
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import tempfile
import time
import uuid

from compiler_checks import app_jobs, check_program
from desktop.recovery import program_output

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
LANG = BUILD / "lang"
CREATOR = r'''-- The session header selects one exact opener.
fn create -> std.session.Prefix = std.session.Prefix { std.session.VERSION, sourceof open_file }

-- Editor revision one.
fn helper -> int = 0

fn open_file = exit (helper ())

fn ordinary -> prog0 = prog open_file

fn main = {
  let file = encode (create ())
  assert file.len == std.session.SIZE
  let prefix = try decode std.session.Prefix file
  print "session " (sys.fs.shared.hex prefix.hash) "\n"
}
'''


def lang(*args):
    return subprocess.check_output([LANG, *args], cwd=ROOT, text=True)


def host(tmp):
    # Literal printing reaches the generic printer without checking its
    # body. A nested prog in that draft must not leak a zero-hash pin.
    printers = tmp / "printers"
    printers.mkdir()
    (printers / "prelude.g").write_text(
        "fn child = { }\nfn printbool x T = { let _ = sourceof (prog child) }\n")
    (printers / "app.g").write_text('fn main = { print "hi" }\n'
                                    'fn explicit = { print "hi"; let _ = prog child }\n')
    requirements = tmp / "requirements"
    lang("build", printers, "app.main", requirements)
    assert len(requirements.read_text().splitlines()) == 1
    lang("build", printers, "app.explicit", requirements)
    _, pin = requirements.read_text().splitlines()
    kind, digest, target = pin.split()
    assert (kind, target) == ("prog", "child") and int(digest, 16) != 0

    tree = tmp / "tree"
    tree.mkdir()
    source = tree / "draw.g"
    source.write_text("""-- Attached
fn helper -> int = 7
fn open_file = exit (helper ())
fn ordinary -> prog0 = prog open_file
fn self -> arr 32 byte = sourceof self
fn left -> arr 32 byte = sourceof right
fn right -> arr 32 byte = sourceof left
fn only_left = {
  let h = left ()
  exit (int h[0])
}
fn main = {
  let p = prog open_file
  let _ = p
  let a = self ()
  let b = left ()
  let c = right ()
  let d = sourceof open_file
  exit (int (a[0] ^ b[1] ^ c[2] ^ d[3]))
}
""")
    legacy = tree / "legacy.g"
    legacy.write_text("fn sourceof x int -> int = x\nfn old -> int = sourceof 1\n")

    (tree / "units.g").write_text("type Time = int\nconst sourceof Time = 1\n"
                                  "fn unfinished -> Time = sourceof\n")
    assert "@units.sourceof" in lang("full", tree, "units.unfinished")
    assert "1" in lang("full", tree, "legacy.old")
    assert lang("hash", tree, "legacy.old").split()[1] != "-"
    image = "0xab," + "0x00," * 30 + "0xcd,"
    assert image in lang("build", "lang/test/build_prog.g")

    def graph(*args):
        return lang("graph", tmp / "store", *args)

    def snapshot(opener):
        names = [opener, "draw.main", "draw.ordinary", "draw.self", "draw.left", "draw.right"]
        ids = {}
        for name in names:
            bound, code, _ = graph("hash", "edit", name).split()
            assert code == lang("hash", tree, name).split()[1], name
            ids[name] = (bound, code)
        c = lang("build", tree, "draw.main")
        only_left = lang("build", tree, "draw.only_left")
        for target in [opener, *names[3:]]:
            literal = "".join("0x" + b + "," for b in re.findall("..", ids[target][0]))
            assert literal in c, target
            assert (literal in only_left) == (target == "draw.right"), target
        return ids[opener], ids["draw.main"], ids["draw.ordinary"], c

    graph("open", "main", "edit")
    graph("import", "edit", tree)
    a = snapshot("draw.open_file")
    legacy.write_text(legacy.read_text().replace("sourceof 1", "sourceof 2"))
    graph("import", "edit", tree)
    assert snapshot("draw.open_file") == a
    source.write_text(source.read_text().replace("Attached", "Changed"))
    graph("import", "edit", tree)
    b = snapshot("draw.open_file")
    assert a[0][0] != b[0][0] and a[0][1] == b[0][1]
    assert a[1][1] != b[1][1] and a[2][1] == b[2][1]
    for old, new, rename in [("draw.open_file", "paint.open_file", False),
                             ("paint.open_file", "paint.start", True)]:
        graph("move", "edit", old, new)
        tree = tmp / new
        graph("export", "edit", tree)
        c = snapshot(new)
        assert c[0][0] != b[0][0] and c[1][1] != b[1][1]
        assert (c[0][1] != b[0][1]) == rename
        assert (c[2][1] != b[2][1]) == rename
        b = c
    # Equal layout is insufficient for an exact declaration check.
    protocol = tree / "protocol.g"
    protocol.write_text("""-- Original
type OpenFile = rec id int
type Other = rec id int
fn main = {
  let a = sourceof OpenFile
  let b = sourceof Other
  exit (int (a[0] ^ b[0]))
}
""")
    def declarations():
        graph("import", "edit", tree)
        a, b, main = (graph("hash", "edit", "protocol." + name).split()
                      for name in ("OpenFile", "Other", "main"))
        assert a[0] != b[0] and a[1] == b[1]
        assert main[1] == lang("hash", tree, "protocol.main").split()[1]
        emitted = lang("build", tree, "protocol.main")
        for target in (a, b):
            assert "".join("0x" + x + "," for x in re.findall("..", target[0])) in emitted
        return a[0], b[0], main[1]

    first, other, code = declarations()
    protocol.write_text(protocol.read_text().replace("Original", "Revised"))
    revised, same, new_code = declarations()
    assert first != revised and other == same and code != new_code
    for expr in ["int", "p", "(prog paint.start)", "exit", "1", "paint.start paint.start"]:
        (tree / "bad.g").write_text(f"fn bad p prog0 -> arr 32 byte = sourceof {expr}\n")
        r = subprocess.run([LANG, "check", tree, "bad.bad"], capture_output=True, text=True)
        assert r.returncode == 1 and "sourceof takes" in r.stderr, r
    # Each digest takes four of the 65536 slots shared with folded records.
    pool = tmp / "pool"
    pool.mkdir()
    for count, extra, error in [(16384, "", ""), (16385, "", "shared constant field space"),
                                (16383, "d int", ""), (16383, "d int, e int", "65536 slots")]:
        record = f"type R = rec a int, b int, c int, {extra}\nconst X R = R {{ }}\n" if extra else ""
        (pool / "limit.g").write_text(record + "fn take h arr 32 byte = { let _ = h }\n"
                                     "fn main = {\n" + "  take (sourceof main)\n" * count
                                     + ("  let _ = X\n" if extra else "") + "  exit 0\n}\n")
        r = subprocess.run([LANG, "hash", pool, "limit.main"], capture_output=True, text=True)
        assert r.returncode == int(bool(error)) and error in r.stderr, r
    print("sourceof host passed")


def guest(tmp):
    name = "sourceof" + uuid.uuid4().hex[:8]
    disk = tmp / "disk.img"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    link = BUILD / (name + ".store.img")
    console = BUILD / (name + ".console")
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))

    def garden(op, *args, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           env=dict(os.environ, GARDEN_PROFILE=str(tmp)), input=stdin,
                           capture_output=True, text=True, timeout=240)
        assert r.returncode == 0, (op, args, r.stdout, r.stderr)
        return r.stdout.strip()

    def ids(fn, where="main"):
        a, b = re.findall("[0-9a-f]{64}", garden("src", "hash", where, "creator." + fn))
        return a, b

    def jobs():
        return app_jobs(console.read_text(errors="replace"))

    def build(fn, cold):
        samples = []
        before = jobs()
        for _ in range(8):
            t = time.monotonic_ns()
            binary = Path(garden("src", "build", fn + ".main").splitlines()[-1])
            samples.append((time.monotonic_ns() - t) / 1e6)
        print(fn, binary.stat().st_size, "bytes, ms first", round(samples[0], 2),
              "warm median", round(statistics.median(samples[1:]), 2),
              "jobs", jobs() - before, flush=True)
        assert jobs() - before == int(cold)
        return binary.read_bytes()

    def directory_binary():
        with tempfile.TemporaryDirectory() as work:
            c = Path(work) / "creator.c"
            c.write_text(lang("build", tree, "creator.main"))
            subprocess.run([BUILD / "app-backend", "--direct", BUILD / "app.env", c, work],
                           cwd=ROOT, check=True)
            return (Path(work) / "app.bin").read_bytes()

    def start(code, label, digest):
        offset = console.stat().st_size
        result = garden("start", "-w", "100", code, label)
        assert "exited with 0" in result, result
        assert "session " + digest in program_output(console, offset, label)

    link.symlink_to(disk)
    try:
        garden("boot", "offscreen=1", "service=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        probe = tree / "creator.g"
        probe.write_text(CREATOR + "\nfn other = exit 0\n")
        (tree / "control.g").write_text(CREATOR.replace("sourceof open_file", "arr 32 byte"))
        (tree / "typed.g").write_text(CREATOR.replace(
            "sourceof open_file", "try decode arr 32 byte (encode (prog open_file))"))
        garden("src", "import", tree)
        old = ids("open_file")
        root, code = ids("main")
        ordinary = ids("ordinary")
        assert lang("hash", tree, "creator.main").split()[1] == code
        build("control", True)
        build("typed", True)
        original = build("creator", True)
        check_program(original, directory_binary())
        assert bytes.fromhex(old[0]) in original
        start(code, "first", old[0])
        probe.write_text(probe.read_text().replace("exit 0", "exit 1"))
        garden("src", "import", tree)
        assert ids("main") == (root, code) and build("creator", False) == original
        probe.write_text(probe.read_text().replace("revision one", "revision two"))
        garden("src", "import", tree)
        current = ids("open_file")
        assert current[0] != old[0] and current[1] == old[1]
        assert ids("ordinary")[1] == ordinary[1] and ids("main")[1] != code
        revised = build("creator", True)
        check_program(revised, directory_binary())
        assert bytes.fromhex(current[0]) in revised
        start(code, "earlier", old[0])
        start(ids("main")[1], "later", current[0])
        # Only the installed closure contains this third revision.
        garden("src", "open", "main", "offline")
        garden("src", "put", "offline", "creator",
               stdin="-- Editor revision three.\nfn helper -> int = 0\n")
        shared, offline = ids("main", "offline")
        exact = ids("open_file", "offline")[0]
        assert offline not in (code, ids("main")[1])
        probe.write_text(probe.read_text().replace("revision two", "revision three"))
        assert lang("hash", tree, "creator.main").split()[1] == offline
        probe.write_text(CREATOR)  # No directory or ref holds the third revision on replay.
        assert "installed locally" in garden("src", "add", shared)
        garden("src", "abort", "offline")
        before = jobs()
        start(offline, "installed", exact)
        assert jobs() == before + 1
        print("guest passed")
    finally:
        try:
            garden("halt")
        finally:
            link.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--guest", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        host(Path(tmp))
        if args.guest:
            guest(Path(tmp))
