#!/usr/bin/env python3
"""Start programs with blob constants through guest builds, cached binaries and the program catalog."""
import hashlib
import re
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FONT = ROOT / "src/std/text/inter.ttf"
sys.path.insert(0, str(ROOT / "tools"))
from blobid import base58, blob_id  # noqa: E402


def ident(data):
    return base58(blob_id(data))


def main():
    instance = "rl" + uuid.uuid4().hex[:8]

    def garden(op, *args, ok=True, stdin=None):
        result = subprocess.run([BUILD / "garden", op, "-n", instance, *args], cwd=ROOT,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, input=stdin, timeout=130)
        assert (result.returncode == 0) == ok, (op, args, result.stdout)
        return result.stdout

    def boot(*opts, filesystem=True, compiler=False):
        roles = ["gateway=0", "source=1"] + (["fs=2"] if filesystem else [])
        binaries = ["_build/apps/gateway.g.bin", "_build/apps/source.bin"]
        binaries += ["_build/apps/fs.g.bin"] if filesystem else []
        garden("boot", "offscreen=1", "service=0", *([] if compiler else ["buildport=0"]),
               *roles, *opts, *binaries)

    def put(data):
        blob = ident(data)
        assert garden("blob", "put", "-", stdin=data.decode()).strip() == blob
        return blob

    def ran(op, *args, expect=0):
        result = garden(op, "-w", "12", *args)
        started = re.search(r"^garden: cell (\d+) runs ([^,]+),", result, re.M)
        assert started, result
        cell, label = started.groups()
        assert f"garden: cell {cell} ({label}) exited with {expect}" in result[started.end():].splitlines(), result
        return result

    def catalog_run(child, parent, *extra, needs_init=True):
        args = ["./run.sh", "incognito=1", "prog=" + str(child), *("prog=" + p for p in extra), str(parent)]
        result = subprocess.run(args, cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True,
                                text=True, timeout=130)
        console = result.stdout + result.stderr
        assert result.returncode == 0 and "bedrock: cell 0: exit 0:" in console, console
        assert (" is init: every root capability" in console) == needs_init, console

    try:
        with tempfile.TemporaryDirectory(dir=BUILD) as dirname:
            tmp = Path(dirname)
            src = tmp / "src"
            shutil.copytree(ROOT / "src", src)
            stockfont = f'blob "{ident(FONT.read_bytes())}"'
            (src / "mark.g").write_text("const VALUE int = 1\n")

            def probe(tag):
                (src / "probe.g").write_text(
                    f'const STOCK_FONT str = {stockfont}\nconst EMPTY str = blob "{ident(b"")}"\n'
                    f'const TAG str = blob "{ident(tag)}"\n'
                    'global size int = STOCK_FONT.len\nfn main = {\n'
                    '  assert size == 78776 && EMPTY.len == 0 && TAG.len == 3\n'
                    '  assert mark.VALUE >= 1\n'
                    '  let digest = sha256 STOCK_FONT\n'
                    + ''.join(f'  assert digest[{i}] == {b}\n' for i, b in enumerate(hashlib.sha256(FONT.read_bytes()).digest()))
                    + '  print "tag revision " TAG "\\n"\n'
                    + '  let one = TAG[0] == 111\n  let expected = if one then "one" else "two"\n'
                    + '  for i in 0..3 { assert TAG[i] == expected[i] }\n'
                    # Leave a window for a churn child to exit during the probe.
                    + '  std.time.sleep 100ms\n  exit (if one then 1 else 2)\n}\n')

            probe(b"one")
            (src / "stock.g").write_text(f'const FONT str = {stockfont}\n'
                    'fn child out wchan int = { try send out FONT.len }\n'
                    'fn main = {\n  assert FONT.len == 78776\n  let tx, rx = channel int\n'
                    '  let _ = try spawn cell child tx\n  assert (try recv rx) == 78776\n}\n')
            (src / "kid.g").write_text(f'const TAG str = blob "{ident(b"one")}"\npersist calls int\nfn main out wchan int = {{\n'
                                       '  calls = calls + 1\n'
                                       '  try send out (int TAG[0])\n}\n')
            (src / "parent.g").write_text('fn main = {\n  let out, inbox = channel int\n'
                                          '  let _ = try spawn prog kid.main "reader" out\n'
                                          '  assert (try recv inbox) == 111\n}\n')
            # The private blob belongs to a worker that has yet to start.
            # The managed parent's live entry must retain it through fs recovery.
            (src / "delayed.g").write_text(r"""persist visits int

fn hold = {
  visits = visits + 1
  print "prepared reader waiting\n"
  std.time.sleep 5sec
  let out, inbox = channel int
  let worker = try spawn prog kid.main "reader" out
  assert try recv inbox == 111
  assert try await worker == 0
}

fn main = {
  let c = try spawn prog hold "holder"
  assert try await c == 0
  print "prepared reader recovered\n"
}
""")
            (src / "stockkid.g").write_text(f'const FONT str = {stockfont}\npersist calls int\n'
                    'fn main out wchan int = {\n  calls = calls + 1\n'
                    '  try send out FONT.len\n}\n')
            (src / "stockparent.g").write_text('fn main = {\n  let out, inbox = channel int\n'
                    '  let _ = try spawn prog stockkid.main "stockreader" out\n'
                    '  assert (try recv inbox) == 78776\n}\n')
            # Keep the channel open until EXIT so the parent observes the child's
            # termination before it releases the child handle.
            (src / "churn.g").write_text('fn child out wchan int = { exit 0 }\nfn main = {\n'
                    '  let end = monotime () + 3sec\n  var n = 0\n'
                    '  while monotime () < end {\n    let tx, rx = channel int\n    let _ = try spawn cell child tx\n'
                    '    for _ in rx { panic "unexpected child payload" }\n    n = n + 1\n  }\n'
                    '  assert n >= 16\n  print "churn finished " n "\\n"\n}\n')
            boot(compiler=True)
            # The catalog's font needs no put; the empty and 3-byte blobs do.
            put(b"")
            put(b"one")
            garden("src", "import", src)
            first = (src / ".base").read_text().strip()
            started = ran("run", "probe.main", first, expect=1)
            guest = Path(garden("src", "build", "probe.main", first).strip())
            binary = hashlib.sha256(guest.read_bytes()).hexdigest()
            assert f"garden: linked {binary}" in started, started
            assert guest.stat().st_size < 100_000, guest
            garden("src", "open", "main", "edit")
            garden("src", "put", "edit", "mark", stdin="const VALUE int = 2\n")
            assert garden("src", "hash", "edit", "probe.main") != garden("src", "hash", first, "probe.main")
            ran("run", "probe.main", "edit", expect=1)
            ran("load", guest, expect=1)
            garden("build", "stockkid.main", first)
            garden("build", "stockparent.main", first)
            stockkid = next((BUILD / "at" / first).rglob("stockkid.g.bin"))
            stockparent = next((BUILD / "at" / first).rglob("stockparent.g.bin"))
            garden("build", "churn.main", first)
            churn = next((BUILD / "at" / first).rglob("churn.g.bin"))
            garden("build", "parent.main", first)
            parent = next((BUILD / "at" / first).rglob("parent.g.bin"))
            garden("build", "stock.main", first)
            stock = next((BUILD / "at" / first).rglob("stock.g.bin"))
            garden("build", "kid.main", first)
            kid = next((BUILD / "at" / first).rglob("kid.g.bin"))
            # New bytes are a new id: a second revision, while the cached
            # binary keeps the first.
            put(b"two")
            probe(b"two")
            garden("src", "import", src)
            second = (src / ".base").read_text().strip()
            ran("run", "probe.main", second, expect=2)
            ran("start", binary, "cached-one", expect=1)
            for target in ("kid.main", "delayed.hold"):
                garden("src", "build", target, first)
            console = BUILD / (instance + ".console")
            garden("run", "delayed.main", first)
            until = time.monotonic() + 25
            for marker in ("prepared reader waiting", "prepared reader recovered"):
                while marker not in (log := console.read_text(errors="replace")):
                    assert "fault:" not in log and time.monotonic() < until, log[-1800:]
                    time.sleep(.05)
                if marker == "prepared reader waiting":
                    garden("stop", "-w", "4", "2")
                    assert "prepared reader recovered" not in console.read_text(errors="replace")
            garden("halt")
            boot("prog0=/garden/" + str(kid.relative_to(ROOT)))
            ran("load", parent)
            # Prior occupants' EXITED notices can arrive after START for a reused slot.
            # Observe the guest launch itself, from its named start until that slot's next exit.
            console = BUILD / (instance + ".console")
            offset = console.stat().st_size
            garden("load", churn)
            started = garden("start", binary, "during-exits")
            cell = re.search(r"^garden: cell (\d+) runs during-exits,", started, re.M)
            assert cell, started
            slot = cell[1]
            until = time.monotonic() + 15
            while True:
                with console.open("rb") as log:
                    log.seek(offset)
                    data = log.read()
                # Bedrock can write a line in pieces; only completed records are evidence.
                trace = data[:data.rfind(b"\n") + 1].decode(errors="replace")
                began = re.search(rf"^bedrock: cell {slot}: during-exits,.*started by cell", trace, re.M)
                ended = re.search(rf"^bedrock: cell {slot}: ([^\r\n]+)", trace[began.end():], re.M) if began else None
                if ended:
                    assert ended[1].startswith("exit 1:"), ended[1]
                    lifetime = trace[began.end():began.end() + ended.start()]
                    assert "tag revision one" in lifetime
                    # Only churn spawns other children in this interval.
                    assert any(m[1] != slot for m in re.finditer(r"^bedrock: cell (\d+): exit 0:", lifetime, re.M)), lifetime
                    assert "churn finished " not in trace[:began.start()]
                    if "churn finished " in trace:
                        break
                assert time.monotonic() < until, trace[-2000:]
                time.sleep(.1)
            garden("pause", "2")
            garden("start", binary, "paused", ok=False)
            garden("resume", "2")
            ran("start", binary, "renewed", expect=1)
            garden("stop", "-w", "5", "2")
            ran("start", binary, "recovered-one", expect=1)
            garden("halt")
            # Source with no filesystem has the catalog's blobs alone.
            boot(filesystem=False)
            ran("load", stock)
            assert "refused" in garden("start", binary, "denied", ok=False)
            garden("halt")
            garden("boot", "offscreen=1", "buildport=0", "service=0", "gateway=0",
                   "prog0=/garden/" + str(stockkid.relative_to(ROOT)), "_build/apps/gateway.g.bin")
            ran("load", stockparent)
            garden("halt")
            catalog_run(stockkid.relative_to(ROOT), stockparent.relative_to(ROOT))
            catalog_run("_build/tests/prog_reader.g.bin", stock.relative_to(ROOT))
            catalog_run("_build/tests/prog_reader.g.bin", "_build/tests/prog_spawn.g.bin", "_build/tests/prog_writer.g.bin", needs_init=False)
            print("Blob constants: full Noto from the catalog, empty and 3-byte blobs put, initializer, two revisions, "
                  "direct cache, explicit source build, same-binary and separate-program spawn, service recovery, "
                  "no filesystem and bare public catalog passed.")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", instance], cwd=ROOT, capture_output=True, timeout=120)
        (BUILD / (instance + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
