#!/usr/bin/env python3
"""Edit G inside Source, replace one label, then restart offline from its app pin."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import tempfile
import uuid

from desktop.recovery import cell_records, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HASH = r"[a-f0-9]{64}"
APP = """persist count int

fn first b arr byte -> int = int b[0]

fn main = {
  count = count + 1
  commit count
  loop {
    let b = copy "garden runtime sentinel"
    print "runtime visit " count " byte " (first b) "\\n"
    std.time.sleep 100ms
  }
}
"""
# The by-value array copy includes the eight-byte length before the text.
EDIT = """fn memcpy dst view byte, src str = {
  for i in 0..dst.len { dst[i] = src[i] }
  if dst.len == 31 && src[8] == 103 then dst[8] = 71
}
"""


def exercise(profile):
    name = "rtg" + uuid.uuid4().hex[:8]
    disk = profile / "disk.img"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    link = BUILD / (name + ".store.img")
    console = BUILD / (name + ".console")

    def garden(op, *args, stdin=None, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           env=dict(os.environ, GARDEN_PROFILE=str(profile)), input=stdin,
                           text=True, capture_output=True, timeout=150)
        assert (r.returncode == 0) == ok, (op, args, r.stdout, r.stderr)
        return r.stdout.strip() if ok else r.stdout + r.stderr

    def observe(visit, byte, witness=True):
        at = console.stat().st_size
        def seen():
            with console.open("rb") as f:
                f.seek(at)
                lines = f.read().decode(errors="replace")
            return (f"runtime visit {visit} byte {byte}" in lines and
                    (not witness or "runtime visit 1 byte 103" in lines))
        wait(seen, f"visit {visit} byte {byte}")
        cells = cell_records(name)
        print("visit", visit, "byte", byte, cells, flush=True)
        return cells

    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text(APP)
    app = "probe.main"
    link.symlink_to(disk)
    try:
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        garden("src", "open", "main", "trial")
        code = re.findall(HASH, garden("src", "hash", "main", app))[1]
        garden("start", code, "witness")
        original = garden("src", "runtime")
        assert re.fullmatch(HASH, original), original
        first = garden("start", app, "edit", "runtime=" + original)
        rollback = re.search("linked (" + HASH + ")", first)[1]
        before = observe(1, 103)
        garden("src", "put", "trial", "sys.runtime", stdin=EDIT)
        changed = garden("src", "runtime", "trial")
        assert re.fullmatch(HASH, changed) and original != changed, changed
        assert re.findall(HASH, garden("src", "hash", "trial", app))[1] == code
        selected = "runtime=" + changed
        out = garden("start", app, "edit", selected, "at=trial")
        binary = re.search("linked (" + HASH + ")", out)[1]
        assert binary != rollback
        after = observe(2, 71)
        assert before["edit"] != after["edit"]
        for label in before.keys() - {"edit"}:
            assert before[label] == after[label]
        # Zero-initializing an array emits a call back into memset.
        garden("src", "put", "trial", "sys.runtime", stdin="""fn memset dst view byte, value byte = {
  var pattern = arr 8 byte
  for i in 0..8 { pattern[i] = value }
  for i in 0..dst.len { dst[i] = pattern[i % 8] }
}
""")
        assert "runtime cannot call" in garden("src", "runtime", "trial", ok=False)
        garden("src", "put", "trial", "sys.runtime", stdin="fn memcpy = { }\n")
        assert "signature" in garden("src", "runtime", "trial", ok=False)
        garden("src", "put", "trial", "sys.runtime", stdin=(
            "global state byte\nfn memcpy dst view byte, src str = { state = 3 }\n"))
        assert "stateless" in garden("src", "runtime", "trial", ok=False)
        garden("start", app, "edit", "runtime=" + binary, ok=False)
        assert observe(2, 71) == after
        garden("start", rollback, "edit")
        observe(3, 103)
        jobs = console.read_bytes().count(b"cc-service: build ")
        assert binary in garden("start", app, "edit", selected)
        assert console.read_bytes().count(b"cc-service: build ") == jobs
        assert observe(4, 71)["witness"] == before["witness"]
        garden("collect")
        listing = garden("binaries")
        assert changed in listing and f"pin app/edit: {binary}" in listing
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "buildport=0",
               "_build/apps/gateway.g.bin")
        garden("start", binary, "edit")
        observe(5, 71, witness=False)
    finally:
        try:
            if (BUILD / (name + ".pid")).exists():
                garden("halt")
        finally:
            link.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        exercise(Path(tmp))
