#!/usr/bin/env python3
"""Stage a small G system in a new store for a host that boots it by hash.

python3 tests/firecracker/stage.py STORE

Run a plain gmake first, on a Mac. A headless preparation VM of the Mac's own runner
imports the source and stages it: staging asks for a trusted build, which the
Firecracker host has no part in. The system never runs here, so its first
visit happens on the host. Prints the word for the kernel's line, system=ROOT.
"""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
STORE = 256 << 20  # OSTORE_DEVICE_MIN pages of 4 KiB

SYSTEM = '''-- Counts its boots on this store. A second reader of the
-- console can tell which root ran and that its commit survived.
type Startup = rec ready wchan int
persist visits int

fn main boot Startup = {
  bedrock "DIGEST"
  visits = visits + 1
  commit visits
  print "hosted root visit " visits "\\n"
  try send boot.ready 1
}
'''


def main():
    store = Path(sys.argv[1]).resolve()
    with store.open("xb") as f:
        f.truncate(STORE)
    name = "fc" + uuid.uuid4().hex[:8]
    link = BUILD / f"{name}.store.img"
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="gstage-") as tmp:
        env = dict(os.environ, GARDEN_PROFILE=tmp)
        env.pop("GARDEN_BUILD_PORT", None)

        def garden(op, *words):
            done = subprocess.run([BUILD / "garden", op, "-n", name, *words], cwd=ROOT, env=env, text=True,
                                  capture_output=True, timeout=210)
            if done.returncode:
                raise SystemExit(f"garden {op}: {done.stdout}{done.stderr}")
            return done.stdout + done.stderr

        tree = Path(tmp) / "src"
        (tree / "std").mkdir(parents=True)
        shutil.copy(ROOT / "src/std/cell.g", tree / "std")
        shutil.copy(ROOT / "src/prelude.g", tree)
        digest = hashlib.sha256((BUILD / "bedrock").read_bytes()).hexdigest()
        (tree / "system.g").write_text(SYSTEM.replace("DIGEST", digest))
        link.symlink_to(store)
        try:
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")
            try:
                garden("src", "import", str(tree))
                root = re.findall(r"[0-9a-f]{64}", garden("src", "hash", "main", "system.main"))[0]
                staged = garden("stage", root)
                if f"trial: root {root}" not in staged:
                    raise SystemExit(staged)
            finally:
                garden("halt")
        finally:
            link.unlink()
            for suffix in (".pid", ".pid.lock", ".sock", ".peer.sock", ".vault", ".console"):
                (BUILD / (name + suffix)).unlink(missing_ok=True)
    print(f"system={root}")


if __name__ == "__main__":
    main()
