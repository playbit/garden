#!/usr/bin/env python3
"""G4 live Source staging through the operator of a confirmed desktop."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import uuid

from desktop.recovery import cell_records, wait

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(profile):
    name = "stage" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    bedrock = sha256((BUILD / "bedrock").read_bytes()).hexdigest()
    source = sha256((BUILD / "apps/source.bin").read_bytes()).hexdigest()
    (tree / "platform.g").write_text(f'const BEDROCK str = "{bedrock}"\nconst SOURCE str = "{source}"\n')
    # Occupy cell 1 before init starts Source. Its live index differs from
    # the Source binary's position in the service table.
    (tree / "system.g").write_text("""fn main ready wchan int = {
  bedrock platform.BEDROCK
  let tx, rx = channel int
  let _ = try spawn prog helper tx
  assert try recv rx == 1
  print "system revision " (revision ()) "\\n"
  sys.desktop.root.run ready (binary platform.SOURCE)
}

fn helper tx wchan int = {
  try send tx 1
  select { until (monotime () + 600000000000) => exit 0 }
}

fn revision -> int = 1
""")
    # Keep Home named through its persistent visits. It tries the same
    # operator record before presenting. Its connection must refuse it.
    home = tree / "sys/home.g"
    text = home.read_text()
    start = text.index("fn desktop connection")
    end = text.index("\n}", start)
    home.write_text(text[:text.index("{", start)] + """{
  use std.ui std.gateway
  visits = visits + 1
  commit visits
  print "Home visit " visits "\\n"
  var h = connection
  var w = window
  if let g = h.gateway then {
    var request = arr 72 byte
    store request 0 (u32 35)
    store request 4 (u32 64)
    try send g.out (encode request)
    loop {
      let m = try recv g.inbox
      if let e = gateway.fault m then {
        assert e.kind == 35 && e.reason == gateway.ErrorType
        break
      }
      assert gateway.told m
    }
  } else panic "missing gateway"
  ui.describe { ui.text "Live staging" look.ONCHROME }
  ui.present (ref w)
  loop { ui.handle (try recv w.inbox) }
""" + text[end:] + "\npersist visits int\n")

    def garden(op, *args, stdin=None, ok=True):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                           capture_output=True, text=True, input=stdin, timeout=600)
        out = r.stdout + r.stderr
        assert (r.returncode == 0) == ok, (op, args, out[-1600:])
        return out

    def log():
        return console.read_text(errors="replace")

    def revision(n):
        session = f"edit{n}"
        garden("src", "open", "main", session)
        garden("src", "put", session, "system", stdin=f"fn revision -> int = {n}\n")
        garden("src", "commit", session, f"System {n}")
        return garden("src", "hash", "main", "system.main").split()[0]

    def condition(selection):
        return re.search(r"if=[0-9a-f]{64}", garden("roots", selection))[0]

    opts = ["offscreen=1", "network=0", "service=0"]
    with (profile / "disk.img").open("xb") as f:
        f.truncate(512 << 20)
    disk.symlink_to(profile / "disk.img")
    try:
        garden("boot", *opts, "gateway=0", "source=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        a = garden("src", "hash", "main", "system.main").split()[0]
        assert a in garden("stage", a)
        garden("collect")
        garden("activate", a)
        wait(lambda: "current copied to good" in log(), "confirmed desktop")
        before = cell_records(name)
        assert before["source"][0] == 2, before
        first = garden("roots")
        assert first.count("root " + a) == 3, first
        print("confirmed", a, flush=True)

        # The editable ref moves before approval. Only the reviewed hash may run.
        b = revision(2)
        approval = condition(b)
        c = revision(3)
        other = condition(c)
        assert len({a, b, c}) == 3
        garden("stage", b, ok=False)
        assert garden("roots") == first
        assert "changed since review" in garden("stage", c, approval, ok=False)
        assert b in garden("stage", b, approval)
        staged = garden("roots", c)
        assert f"trial: root {b}" in staged and staged.count("root " + a) == 2
        jobs = log().count("cc-service: build ")
        assert "changed since review" in garden("stage", c, other, ok=False)
        assert jobs == log().count("cc-service: build ")
        missing = "ff" * 32
        assert "incomplete local source" in garden("stage", missing, condition(missing), ok=False)
        garden("activate", b, ok=False)
        garden("good", ok=False)
        assert garden("roots", c) == staged
        assert cell_records(name) == before
        assert '"Live staging"' in garden("tree")
        print("staged", b, "while main moved to", c, flush=True)

        garden("collect")
        garden("halt")
        garden("boot", *opts, "buildport=0", "system=" + b)
        wait(lambda: "init: G root ready" in log(), "offline trial")
        assert "Home visit 2" in log()
        assert "system revision 2" in log() and "current copied to good" not in log()
        assert "cc-service:" not in log()
        garden("roots", ok=False)
        print("offline trial presented without promotion")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
