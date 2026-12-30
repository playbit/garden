#!/usr/bin/env python3
"""Edit G inside Source, replace one label, then restart offline from its app pin."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path
import os
import re
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import uuid

from desktop.recovery import cell_records, wait
from portbench import DONE, record, send

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
HASH = r"[a-f0-9]{64}"
# Writing b while a is still read makes b a copy of the whole array, its
# length and text in 31 bytes, which edited.g looks for.
APP = """persist count int

fn main = {
  count = count + 1
  commit count
  let a = copy "garden runtime sentinel"
  loop {
    var b = a
    b[1] = 65
    print "runtime visit " count " byte " (int b[0]) "\\n"
    std.time.sleep 100ms
  }
}
"""
EDIT = (ROOT / "src/tests/compiler/edited.g").read_text()


@contextmanager
def instance(profile, build):
    name = "rtg" + uuid.uuid4().hex[:8]
    disk = profile / "disk.img"
    with disk.open("xb") as f:
        f.truncate(512 << 20)
    link = build / (name + ".store.img")
    console = build / (name + ".console")

    def garden(op, *args, stdin=None, ok=True):
        r = subprocess.run([build / "garden", op, "-n", name, *args], cwd=build.parent,
                           env=dict(os.environ, GARDEN_PROFILE=str(profile)), input=stdin,
                           text=True, capture_output=True, timeout=150)
        assert (r.returncode == 0) == ok, (op, args, r.stdout, r.stderr)
        return r.stdout.strip() if ok else r.stdout + r.stderr

    link.symlink_to(disk)
    try:
        yield name, console, garden
    finally:
        try:
            if (build / (name + ".pid")).exists():
                garden("halt")
        finally:
            link.unlink(missing_ok=True)


def exercise(profile, build=BUILD, *, checked=False):
    def jobs():
        log = console.read_bytes()
        assert b"cc-service: build " not in log
        return log.count(b"native: build ") + log.count(b"native: runtime")

    def observe(visit, byte, witness=True):
        at = console.stat().st_size
        def seen():
            with console.open("rb") as f:
                f.seek(at)
                lines = f.read().decode(errors="replace")
            return (f"runtime visit {visit} byte {byte}" in lines and
                    (not witness or "runtime visit 1 byte 103" in lines))
        wait(seen, f"visit {visit} byte {byte}")
        cells = cell_records(name, build)
        print("visit", visit, "byte", byte, cells, flush=True)
        return cells

    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text(APP)
    app = "probe.main"
    with instance(profile, build) as (name, console, garden):
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        garden("src", "open", "main", "trial")
        code = re.findall(HASH, garden("src", "hash", "main", app))[1]
        original = garden("src", "runtime")
        assert re.fullmatch(HASH, original), original
        wait(lambda: jobs() == 1, "the runtime's job on the console")
        first = garden("start", app, "edit", "runtime=" + original)
        wait(lambda: jobs() == 2, "the program's job on the console")
        rollback = re.search("linked (" + HASH + ")", first)[1]
        # Only edit can satisfy the first output check.
        first_edit = observe(1, 103, witness=False)["edit"]
        garden("start", code, "witness")
        before = cell_records(name, build)
        assert before["edit"] == first_edit and "witness" in before
        garden("pin", "rollback", rollback)
        garden("src", "put", "trial", "sys.runtime", stdin=EDIT)
        before_runtime = jobs()
        changed = garden("src", "runtime", "trial")
        wait(lambda: jobs() == before_runtime + 1, "the changed runtime's job on the console")
        assert re.fullmatch(HASH, changed) and original != changed, changed
        assert re.findall(HASH, garden("src", "hash", "trial", app))[1] == code
        selected = "runtime=" + changed
        # A start holds the agent port from the link to the new label pin.
        # Keep another client's collection waiting for it, so that one runs as
        # soon as the port is free, even if the CLI has yet to read the reply.
        # Those before the start would delete the runtime, so pin it.
        garden("pin", "runtime", changed)
        with socket.socket(socket.AF_UNIX) as sock, ThreadPoolExecutor(1) as pool:
            sock.settimeout(150)
            sock.connect(str(build / (name + ".sock")))
            before_link, waited = jobs(), 0
            start = pool.submit(garden, "start", app, "edit", selected, "at=trial")
            while jobs() == before_link and not start.done():
                sent = time.monotonic()
                send(sock, 15)  # AGENT_COLLECT
                kind, reply = record(sock)
                waited = max(waited, time.monotonic() - sent)
                assert kind == DONE and struct.unpack_from("<II", reply) == (15, 0), (kind, reply)
                assert struct.unpack_from("<q", reply, 8)[0] >= 0, reply
            out = start.result()
            wait(lambda: jobs() == before_link + 1, "the cold link's job on the console")
            # The link takes over a second, a collection a few milliseconds.
            assert waited > .1, ("missed the cold link", waited)
        binary = re.search("linked (" + HASH + ")", out)[1]
        assert binary != rollback
        # From here the app alone keeps its runtime.
        garden("unpin", "runtime")
        garden("collect")
        listing = garden("binaries")
        for kept in binary, changed:
            assert f"binary {kept}: " in listing, listing
        after = observe(2, 71)
        assert before["edit"] != after["edit"]
        for label in before.keys() - {"edit"}:
            assert before[label] == after[label]
        # A runtime must not recurse, either explicitly or via a
        # memory helper introduced by lowering.
        garden("src", "put", "trial", "sys.runtime", stdin=(
            "fn memset dst view byte, value byte = { memset dst value }\n"))
        assert "Recursion" in garden("src", "runtime", "trial", ok=False)
        # Zeroing an aggregate would need memset. The native runtime
        # subset refuses the aggregate itself.
        garden("src", "put", "trial", "sys.runtime", stdin="""fn memset dst view byte, value byte = {
  var pattern = arr 8 byte
  for i in 0..8 { pattern[i] = value }
  for i in 0..dst.len { dst[i] = pattern[i % 8] }
}
""")
        why = "unsupported native input" if checked else "unsupported runtime expression"
        assert why in garden("src", "runtime", "trial", ok=False)
        garden("src", "put", "trial", "sys.runtime", stdin="fn memcpy = { }\n")
        assert "signature" in garden("src", "runtime", "trial", ok=False)
        garden("src", "put", "trial", "sys.runtime", stdin=(
            "global state byte\nfn memcpy dst view byte, src str = { state = 3 }\n"))
        assert "stateless" in garden("src", "runtime", "trial", ok=False)
        garden("start", app, "edit", "runtime=" + binary, ok=False)
        assert observe(2, 71) == after
        garden("start", rollback, "edit")
        garden("unpin", "rollback")
        observe(3, 103)
        before_hit = jobs()
        assert binary in garden("start", app, "edit", selected)
        assert jobs() == before_hit
        assert observe(4, 71)["witness"] == before["witness"]
        garden("collect")
        listing = garden("binaries")
        assert changed in listing and f"pin app/edit: {binary}" in listing
        garden("halt")
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "buildport=0",
               "_build/apps/gateway.g.bin")
        garden("start", binary, "edit")
        observe(5, 71, witness=False)
        assert jobs() == 0


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        exercise(Path(tmp))
