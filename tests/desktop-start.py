#!/usr/bin/env python3
"""G4 checked launch, label ownership and clipboard lifetime on a Mac desktop."""
import argparse
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

from desktop.recovery import cell_records, wait as eventually

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(profile, native=False):
    name = "g4" + uuid.uuid4().hex[:8]
    env = dict(os.environ, GARDEN_PROFILE=str(profile))
    cli = BUILD / "garden"
    if native:
        cli = BUILD / "ClipboardTest.app/Contents/MacOS/garden"
        env["GARDEN_TEST_PASTEBOARD"] = str(uuid.uuid4())
    console = BUILD / (name + ".console")
    disk = BUILD / (name + ".store.img")
    tree = profile / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
    # F12 faults only this staged Home, after it has received real Input.
    driver = tree / "sys/desktop.g"
    text = driver.read_text()
    hook = "fn oninput c ref Caps, r InputRecord = {"
    assert text.count(hook) == 1
    driver.write_text(text.replace(hook, hook + '''
  if r.kind == Key && r.code == 88 && r.value == 1 then panic "test: replace Home"'''))
    bedrock = sha256((BUILD / "bedrock").read_bytes()).hexdigest()
    source = (ROOT / "src/c/source.binary.g").read_text().strip()
    (tree / "platform.g").write_text(f'const BEDROCK str = "{bedrock}"\nconst SOURCE str = "{source}"\n')
    # Seed an actual conversation in the named child table used before G4
    # session recovery. A direct start with the same printed path misses it.
    home = tree / "sys/home.g"
    home.write_text(home.read_text() + """
fn seed tx wchan int = {
  data.live = true
  data.begin ()
  assert data.say data.MAIN "prior conversation" "" == 2
  try send tx 1
}
""")
    (tree / "system.g").write_text("""persist seeded bool

fn main ready wchan int = {
  bedrock platform.BEDROCK
  let tx, rx = channel int
  let _ = try spawn prog helper tx
  assert try recv rx == 1
  if !seeded then {
    let seed, done = channel int
    let _ = try spawn prog sys.home.seed "home" seed
    assert try recv done == 1
    if let _ = recv done then panic "unexpected seed message"
    seeded = true
    commit seeded
  }
  sys.desktop.root.run ready (binary platform.SOURCE)
}

fn helper tx wchan int = {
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
        r = subprocess.run([cli, op, "-n", name, *args], cwd=ROOT, env=env,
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

    def conversation():
        thread = garden("thread", "read", "2")
        assert "Person: prior conversation" in thread, thread

    def boot(root):
        garden("boot", "offscreen=1", "service=0", "network=0", "system=" + root)
        wait("init: G root ready")
        conversation()

    def jobs():
        return log().count("cc-service: build ")

    def clipboard():
        def replace():
            before = cell_records(name)
            marker = "replacement compositor presented its first frame"
            count = log().count(marker)
            garden("input", "key 88 down", "key 88 up")
            eventually(lambda: log().count(marker) > count, "replacement presentation")
            conversation()
            after = cell_records(name)
            assert before["#system.home"] != after["#system.home"]
            for label, identity in before.items():
                if label != "#system.home":
                    assert after[label] == identity, (label, before, after)
            print("Home replaced", before["#system.home"], after["#system.home"],
                  "clipboard", after["#clipboard"], flush=True)

        def shown(text):
            def check():
                scene = garden("tree")
                return f'"{text}"' in scene and ('"garden"' in scene) == (text == "garden")
            eventually(check, f"Home composer showing {text!r}")

        def focus():
            shown("Let's make something")
            garden("input", "move 1140 764", "down left", "up left")

        def chord(code):
            garden("input", "key 125 down", f"key {code} down", f"key {code} up", "key 125 up")

        focus()
        garden("input", *(f"key {code} {action}" for code in (34, 30, 19, 32, 18, 49)
                          for action in ("down", "up")))
        shown("garden")
        chord(30)  # Select All
        chord(46)  # Copy
        garden("input", "key 14 down", "key 14 up")
        shown("Let's make something")
        chord(47)  # Paste into the original Home.
        shown("garden")
        chord(30)
        garden("input", "key 14 down", "key 14 up")
        shown("Let's make something")
        replace()
        focus()
        chord(47)
        shown("garden")
        print("Home copied and pasted garden across replacement", flush=True)

        # Headless ports and pending reads belong to the session.
        garden("load", "_build/tests/clipboard_provider.g.bin", "clipboard")
        wait("clipboard-provider: ready")
        provider = next(str(slot) for label, (slot, _) in cell_records(name).items()
                        if label.endswith("/clipboard_provider.g.bin"))
        garden("pause", provider)
        garden("load", "_build/tests/clipboard_admission.g.bin", "clipboard")
        wait("clipboard admission: eight reads pending")
        replace()
        garden("stop", "-w", "5", provider)
        wait("clipboard admission: reader received eight provider losses")

    def native_clipboard(root):
        # Presentation can sleep on a locked Mac. The service can still
        # publish from a headless provider to the private pasteboard.
        garden("boot", "background=1", "service=0", "network=0", "system=" + root)
        wait("home: on screen")
        holders = {}
        for label, (slot, _) in cell_records(name).items():
            for cap in garden("caps", str(slot)).splitlines():
                if "virt clipboard" in cap:
                    holders[label] = cap
        assert set(holders) == {"#clipboard", "/garden/_build/apps/init.bin"}, holders
        assert "virt clipboard READ|WRITE," in holders["#clipboard"], holders
        garden("load", "_build/tests/clipboard_provider.g.bin", "clipboard")
        wait("clipboard-provider: ready")
        data = subprocess.check_output([BUILD / "test-clipboard-native", "read-text",
                                        env["GARDEN_TEST_PASTEBOARD"]], timeout=10)
        assert data == b"local clipboard", data
        garden("halt")
        print("Verified device holders and the private native pasteboard", flush=True)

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
        for role in ("#system", "#gateway", "#clipboard", "#gpu", "source", "vault", "#system.home"):
            slot = re.search(r"cell (\d+): " + re.escape(role) + ",", cells)
            assert slot, cells
            caps = garden("caps", slot[1])
            if role == "#gateway":
                assert "Instance READ," in caps and "Input WRITE," in caps, caps
            else:
                assert "Instance" not in caps, (role, caps)
            assert "refuses to pause" in garden("pause", slot[1], ok=False)
        for reserved in ("source", "#system", "#gateway", "gateway", "#clipboard", "clipboard",
                         "#gpu", "vault", "/garden/_build/apps/init.bin"):
            garden("start", one, reserved, ok=False)
            garden("retire", reserved, ok=False)
        garden("good", ok=False)
        garden("roots", ok=False)
        clipboard()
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
        if native:
            native_clipboard(desktop)

        # A checked program with the right grant type still cannot claim
        # the managed clipboard's device or serve other applications.
        service = tree / "sys/clipboard.g"
        original = service.read_text()
        service.write_text(original.replace("fn main startup cap Mailbox = {", 'fn main startup cap Mailbox = {\n  print "alternate clipboard\\n"'))
        altered = stage()
        assert altered != desktop
        refused = garden("boot", "offscreen=1", "service=0", "network=0", "system=" + altered, ok=False)
        assert "clipboard differs from boot manifest" in refused, refused
        assert "alternate clipboard" not in log()
        service.write_text(original)

        # The same G interface with different executable bytes has only
        # inspection, Source and halt, even with a verified compiler.
        gateway = tree / "sys/gateway.g"
        gateway.write_text(gateway.read_text().replace("fn main initial rchan Boot = {", 'fn main initial rchan Boot = {\n  print "alternate gateway\\n"'))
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
        subprocess.run([cli, "halt", "-n", name], cwd=ROOT, env=env,
                       capture_output=True, timeout=30)
        if native:
            subprocess.run([BUILD / "test-clipboard-native", "release", env["GARDEN_TEST_PASTEBOARD"]],
                           timeout=10)
        disk.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true", help="also verify private AppKit publication")
    args = parser.parse_args()
    if args.native:
        subprocess.run(["gmake", "_build/test-clipboard-native", "_build/ClipboardTest.app.ok"],
                       cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory() as directory:
        exercise(Path(directory), args.native)
