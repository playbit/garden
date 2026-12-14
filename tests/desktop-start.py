#!/usr/bin/env python3
"""G4 checked launch and label ownership on a source-selected Mac desktop."""
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(profile):
    name = "g4" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    bedrock = sha256((BUILD / "bedrock").read_bytes()).hexdigest()
    source = (ROOT / "src/c/source.binary.g").read_text().strip()
    (tree / "platform.g").write_text(f'const BEDROCK str = "{bedrock}"\nconst SOURCE str = "{source}"\n')
    (tree / "system.g").write_text("""fn main = {
  bedrock platform.BEDROCK
  let tx, rx = channel int
  let _ = try spawn prog helper tx
  assert try recv rx == 1
  sys.desktop.root.run (binary platform.SOURCE)
}

fn helper = {
  let tx, _ = endpoint int
  try send tx 1
  select { until (monotime () + 400000000000) => exit 0 }
}
""")
    app = (ROOT / "src/tests/clicker.g").read_text().replace("4000000000 +", "400000000000 +")
    app = app.replace('for c in "none" { push t c }', 'digits t (revision ())')
    (tree / "editor.g").write_text(app.replace("  let ring =", """  visits = visits + 1
  commit visits
  print "edition " (revision ()) " visit " visits "\\n"
  visits = visits + 1000
  let ring =""") + "\npersist visits int\nfn revision -> int = 1\n")
    (tree / "plain.g").write_text('fn main = print "plain exit\\n"\n')
    secret = profile / "device.secret"
    secret.touch(mode=0o600)
    secret.write_bytes(os.urandom(32))

    def log():
        return console.read_text(errors="replace") if console.exists() else ""

    def garden(op, *args, ok=True, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, env=env,
                           capture_output=True, input=stdin, text=True, timeout=240)
        out = r.stdout + r.stderr
        assert (r.returncode == 0) == ok, (op, args, out, log()[-2500:])
        return out

    def wait(marker):
        until = time.monotonic() + 10
        while marker not in log():
            assert time.monotonic() < until, (marker, log()[-2500:])
            time.sleep(.02)

    def stage():
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        root = garden("src", "hash", "main", "system.main").split()[0]
        assert root in garden("stage", root)
        # The slot alone must retain the checked service bindings.
        garden("collect")
        garden("halt")
        print("staged", root, flush=True)
        return root

    def boot(root):
        garden("boot", "offscreen=1", "service=0", "network=0", "system=" + root)
        wait("init: G root ready")

    def jobs():
        return log().count("cc-service: build ")

    def launch(code, revision, visit):
        out = garden("start", code, "notes", "client")
        assert "first frame is" in out or "put its nodes by frame" in out, (out, log()[-2500:])
        wait(f"edition {revision} visit {visit}\n")
        live = re.findall(r"cell (\d+): notes, (?:waiting|runnable)", garden("cells"))
        assert len(live) == 1 and f"cell {live[0]} runs notes" in out, out
        assert any(f"cell/{live[0]}/node/" in row and f'"clicked: {revision}"' in row
                   for row in garden("tree").splitlines()), out
        assert f"pin app/notes: {code}" in garden("binaries")
        print("edition", revision, "visit", visit, "builds", jobs(), out.strip(), flush=True)
        return live[0]

    with (profile / "disk.img").open("xb") as f:
        f.truncate(512 << 20)
    disk.symlink_to(profile / "disk.img")
    try:
        desktop = stage()
        boot(desktop)
        assert jobs() == 0
        one = garden("src", "hash", "main", "editor.main").split()[1]
        cells = garden("cells")
        # A child started before the desktop holds the former gateway slot.
        assert "cell 1: #system#0," in cells, cells
        assert "refuses to pause" in garden("pause", "1", ok=False)
        for role in ("#system", "#gateway", "source", "vault", "#system.home"):
            slot = re.search(r"cell (\d+): " + re.escape(role) + ",", cells)
            assert slot, cells
            caps = garden("caps", slot[1])
            if role == "#gateway":
                assert "Instance READ," in caps and "Input WRITE," in caps, caps
            else:
                assert "Instance" not in caps, (role, caps)
            assert "refuses to pause" in garden("pause", slot[1], ok=False)
        for reserved in ("source", "#system", "#gateway", "gateway", "vault", "/garden/_build/apps/init.bin"):
            garden("start", one, reserved, ok=False)
            garden("retire", reserved, ok=False)
        garden("good", ok=False)
        garden("roots", ok=False)
        assert jobs() == 0
        launch(one, 1, 1)
        exported = Path(garden("src", "build", "editor.main").strip().splitlines()[-1])
        assert exported.stat().st_size and jobs() == 1
        launch(one, 1, 2)
        assert jobs() == 1
        garden("src", "open", "main", "edit")
        garden("src", "put", "edit", "editor", stdin="fn revision -> int = 2\n")
        garden("src", "commit", "edit", "Revision two")
        two = garden("src", "hash", "main", "editor.main").split()[1]
        assert one != two
        cell = launch(two, 2, 3)
        assert "is paused" in garden("pause", cell)
        assert "is running" in garden("resume", cell)
        assert jobs() == 2
        garden("src", "open", "main", "broken")
        garden("src", "put", "broken", "editor", stdin="fn revision -> int = false\n")
        failed = garden("src", "build", "editor.main", "broken", ok=False)
        assert "bool" in failed and "int" in failed, failed
        garden("src", "abort", "broken")
        missing = "ed" * 32
        refused = garden("start", missing, "notes", "client", ok=False)
        assert missing in refused and "no checked local program" in refused, refused
        assert jobs() == 2
        assert f"cell {cell}: notes, " in garden("cells")
        assert f"pin app/notes: {two}" in garden("binaries")
        assert "(-7)" in garden("retire", "notes", ok=False)
        garden("collect")
        garden("src", "export", tree)
        garden("halt")
        boot(desktop)
        cell = launch(two, 2, 4)
        assert jobs() == 0
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (name + ".vault"), secret],
                       cwd=ROOT, check=True, timeout=20)
        garden("stop", cell)
        garden("retire", "notes")
        launch(two, 2, 1)
        assert jobs() == 0
        assert "exited with 0" in garden("start", "-w", "5", "plain.main", "plain")
        garden("halt")

        # The same G interface with different executable bytes has only
        # inspection, Source and halt, even with a verified compiler.
        gateway = tree / "sys/gateway.g"
        gateway.write_text(gateway.read_text().replace("fn main = {", 'fn main = {\n  print "alternate gateway\\n"'))
        other = stage()
        assert other != desktop
        boot(other)
        assert "alternate gateway" in log()
        garden("start", one, "notes", ok=False)
        garden("retire", "notes", ok=False)
        garden("binaries", ok=False)
        garden("halt")
        print("G4 replacement, persistent hit, retirement, exit and restricted gateway passed")
    finally:
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory))
