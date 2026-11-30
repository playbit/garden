#!/usr/bin/env python3
"""Exercise executable resource bindings through the SDK, source build and program catalog."""
import hashlib
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FONT = ROOT / "tools/ui-assets/colr/Noto-COLRv1.ttf"


def main():
    instance = "resources-" + uuid.uuid4().hex[:8]

    def garden(op, *args, ok=True, stdin=None):
        result = subprocess.run([BUILD / "garden", op, "-n", instance, *args], cwd=ROOT,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, input=stdin, timeout=130)
        assert (result.returncode == 0) == ok, (op, args, result.stdout)
        return result.stdout

    def boot(*opts, grant=True, compiler=False):
        options = ["sourceassets=1"] if grant else []
        garden("boot", "offscreen=1", "service=0", *([] if compiler else ["buildport=0"]),
               "gateway=0", "source=1", "fs=2", *options, *opts,
               "_build/apps/gateway.bin", "_build/apps/source.bin", "_build/apps/fs.g.bin")

    def ran(op, *args, expect=0):
        result = garden(op, "-w", "12", *args)
        started = re.search(r"^garden: cell (\d+) runs ([^,]+),", result, re.M)
        assert started, result
        cell, label = started.groups()
        assert f"garden: cell {cell} ({label}) exited with {expect}" in result[started.end():].splitlines(), result

    def catalog_run(child, parent, *options):
        args = ["./run.sh", "incognito=1", *options, "prog=" + str(child), str(parent)]
        result = subprocess.run(args, cwd=ROOT, capture_output=True, text=True, timeout=90)
        console = result.stdout + result.stderr
        assert result.returncode == 0 and "sv: cell 0: exit 0:" in console, console

    try:
        with tempfile.TemporaryDirectory(dir=BUILD) as dirname:
            tmp = Path(dirname)
            src = tmp / "src"
            shutil.copytree(ROOT / "src", src)
            shutil.copyfile(FONT, src / "sys/noto-emoji.ttf")
            (src / "empty").write_bytes(b"")
            (src / "tag").write_bytes(b"one")
            (src / "mark.g").write_text("const VALUE int = 1\n")
            (src / "probe.g").write_text(
                'resource NOTO_EMOJI "sys/noto-emoji.ttf"\nresource EMPTY "empty"\nresource TAG "tag"\n'
                'global size int = NOTO_EMOJI.len\nfn main = {\n'
                '  assert size == 5038236 && EMPTY.len == 0 && TAG.len == 3\n'
                '  assert mark.VALUE >= 1\n'
                '  let digest = sha256 NOTO_EMOJI\n'
                + ''.join(f'  assert digest[{i}] == {b}\n' for i, b in enumerate(hashlib.sha256(FONT.read_bytes()).digest()))
                + '  print "resource revision " TAG "\\n"\n'
                + '  let one = TAG[0] == 111\n  let expected = if one then "one" else "two"\n'
                + '  for i in 0..3 { assert TAG[i] == expected[i] }\n  exit (if one then 1 else 2)\n}\n')
            (src / "stock.g").write_text('resource FONT "sys/noto-emoji.ttf"\n'
                    'fn child out wchan int = { try send out FONT.len }\n'
                    'fn main = {\n  assert FONT.len == 5038236\n  let tx, rx = channel int\n'
                    '  let c = try spawn child tx\n  assert (try recv rx) == 5038236\n}\n')
            (src / "kid.g").write_text('resource TAG "tag"\npersist calls int\nfn main = {\n'
                                       '  let out, inbox = endpoint int\n  calls = calls + 1\n'
                                       '  try send out (int TAG[0])\n}\n')
            (src / "parent.g").write_text('fn main = {\n  let out, inbox = channel int\n'
                                          '  let child = try spawn (prog kid.main) "reader" out\n'
                                          '  assert (try recv inbox) == 111\n}\n')
            (src / "stockkid.g").write_text('resource FONT "sys/noto-emoji.ttf"\npersist calls int\n'
                    'fn main = {\n  let out, inbox = endpoint int\n  calls = calls + 1\n'
                    '  try send out FONT.len\n}\n')
            (src / "stockparent.g").write_text('fn main = {\n  let out, inbox = channel int\n'
                    '  let child = try spawn (prog stockkid.main) "stockreader" out\n'
                    '  assert (try recv inbox) == 5038236\n}\n')
            # Keep the channel open until EXIT so the parent observes the child's
            # termination before it releases the child handle.
            (src / "churn.g").write_text('fn child out wchan int = { exit 0 }\nfn main = {\n'
                    '  let end = monotime () + 3sec\n  var n = 0\n'
                    '  while monotime () < end {\n    let tx, rx = channel int\n    let c = try spawn child tx\n'
                    '    for v in rx { panic "unexpected child payload" }\n    n = n + 1\n  }\n'
                    '  assert n >= 16\n  print "churn finished " n "\\n"\n}\n')
            boot("fsids=41000-41400", compiler=True)
            garden("src", "import", src)
            first = (src / ".base").read_text().strip()
            ran("run", "probe.main", first, expect=1)
            local = next((BUILD / "at" / first).rglob("probe.g.bin"))
            binary = hashlib.sha256(local.read_bytes()).hexdigest()
            assert local.stat().st_size < 100_000, local
            garden("src", "open", "main", "edit")
            garden("src", "put", "edit", "mark", stdin="const VALUE int = 2\n")
            assert garden("src", "hash", "edit", "probe.main") != garden("src", "hash", first, "probe.main")
            ran("run", "probe.main", "edit", expect=1)
            guest = Path(garden("src", "build", "probe.main", first).strip())
            ran("load", guest, expect=1)
            garden("build", "stockkid.main", first)
            garden("build", "stockparent.main", first)
            stockkid = next((BUILD / "at" / first).rglob("stockkid.g.bin"))
            stockparent = next((BUILD / "at" / first).rglob("stockparent.g.bin"))
            garden("build", "churn.main", first)
            churn = next((BUILD / "at" / first).rglob("churn.g.bin"))
            garden("build", "kid.main", first)
            kid = next((BUILD / "at" / first).rglob("kid.g.bin"))
            # Moving a binding preserves the G value and gives the new path its own enrollment.
            (src / "renamed").write_bytes(b"one")
            probe = src / "probe.g"
            probe.write_text(probe.read_text().replace('"tag"', '"renamed"'))
            garden("src", "import", src)
            moved = (src / ".base").read_text().strip()
            assert garden("src", "hash", moved, "probe.main").split()[1] == garden("src", "hash", first, "probe.main").split()[1]
            ran("run", "probe.main", moved, expect=1)
            moved_bin = next((BUILD / "at" / moved).rglob("probe.g.bin"))
            assert hashlib.sha256(moved_bin.read_bytes()).hexdigest() != binary
            ran("load", Path(garden("src", "build", "probe.main", moved).strip()), expect=1)
            ran("start", binary, "original-path", expect=1)
            # Even a byte-identical manifest grants nothing to a different, unregistered binary.
            changed = tmp / "other.bin"
            body = bytearray(local.read_bytes())
            body[body.index(b"resource revision")] = ord("R")
            changed.write_bytes(body)
            assert "refused" in garden("load", changed, ok=False)
            (src / "renamed").write_bytes(b"two")
            garden("src", "import", src)
            second = (src / ".base").read_text().strip()
            ran("run", "probe.main", second, expect=2)
            ran("start", binary, "cached-one", expect=1)
            garden("halt")
            boot("prog0=/garden/" + str(kid.relative_to(ROOT)))
            ran("run", "parent.main", first)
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
                # The supervisor can write a line in pieces; only completed records are evidence.
                trace = data[:data.rfind(b"\n") + 1].decode(errors="replace")
                began = re.search(rf"^sv: cell {slot}: during-exits,.*started by cell", trace, re.M)
                ended = re.search(rf"^sv: cell {slot}: ([^\r\n]+)", trace[began.end():], re.M) if began else None
                if ended:
                    assert ended[1].startswith("exit 1:"), ended[1]
                    lifetime = trace[began.end():began.end() + ended.start()]
                    assert "resource revision one" in lifetime
                    # Only churn spawns other children in this interval.
                    assert any(m[1] != slot for m in re.finditer(r"^sv: cell (\d+): exit 0:", lifetime, re.M)), lifetime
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
            boot(grant=False)
            ran("run", "stock.main", first)
            stock = next((BUILD / "at" / first).rglob("stock.g.bin"))
            assert "refused" in garden("start", binary, "denied", ok=False)
            # A stock-only mirror works without a filesystem grant. An explicit
            # request ID asks for an editor receipt, and private bytes still need a grant.
            public = tmp / "public"
            (public / "stock").mkdir(parents=True)
            public_file = public / "stock/noto.ttf"
            (public / "publicdemo.g").write_text('resource FONT "stock/noto.ttf"\nfn main = {\n'
                    '  if FONT.len == 5038236 then return\n'
                    '  let expected = "private"\n  assert FONT.len == expected.len\n'
                    '  for i in 0..7 { assert FONT[i] == expected[i] }\n  exit 7\n}\n')
            shutil.copyfile(FONT, public_file)
            garden("src", "import", public, "123456789abcdef0123456789abcdef0", ok=False)
            garden("src", "import", public)
            ran("run", "publicdemo.main", "main")
            public_file.write_bytes(b"private")
            garden("src", "import", public, ok=False)
            ran("run", "publicdemo.main", "main")
            garden("halt")
            # Reopen the same disk with a working grant. The first editor import
            # gives the formerly public-only declaration its own retained FileRef.
            boot("fsids=41000-41400")
            shutil.copyfile(FONT, public_file)
            garden("src", "import", public)
            selected = garden("src", "binding", "mirror", "publicdemo.FONT").split()
            assert len(selected) == 4 and selected[-1] == "5038236", selected
            public_file.write_bytes(b"private")
            garden("src", "import", public)
            assert garden("src", "binding", "mirror", "publicdemo.FONT").split()[0] == selected[0]
            ran("run", "publicdemo.main", "main", expect=7)
            garden("halt")
            garden("boot", "offscreen=1", "buildport=0", "service=0", "gateway=0",
                   "prog0=/garden/" + str(stockkid.relative_to(ROOT)), "_build/apps/gateway.bin")
            ran("load", stockparent)
            garden("halt")
            catalog_run(stockkid.relative_to(ROOT), stockparent.relative_to(ROOT))
            catalog_run("_build/tests/progreader.g.bin", stock.relative_to(ROOT))
            catalog_run("_build/tests/progreader.g.bin", "_build/tests/progspawn.g.bin", "cells=2")
            print("Executable resources: full Noto, empty slot, initializer, two revisions, direct cache, "
                  "path-only rename, independent source build, same-binary and separate-program spawn, service recovery, bare public catalog, missing private grant and public-to-private editing passed.")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", instance], cwd=ROOT, capture_output=True)
        (BUILD / (instance + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
