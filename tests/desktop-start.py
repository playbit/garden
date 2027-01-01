#!/usr/bin/env python3
"""G4 checked launch, label ownership and clipboard lifetime on a Mac desktop."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

from compiler_checks import app_jobs
from desktop.recovery import cell_records, show_home, wait as eventually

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
    # Only the staged Home handles these test keys. Fail a replacement
    # before its first frame, exit cleanly, or fault after real Input.
    driver = tree / "sys/desktop.g"
    text = driver.read_text()
    hook = "fn oninput c ref Caps, r InputRecord = {"
    assert text.count(hook) == 1
    start = "  host.mode = try display.info host.Mode c.display"
    assert text.count(start) == 1
    driver.write_text(text.replace(hook, hook + """
  if r.kind == Key && r.value == 1 then {
    if r.code == 68 then {
      -- A duplicate reply on the dying control port cannot confirm its successor.
      try send c.ready std.scene.host.Boot { }
      fail_next = 2
      commit fail_next
      panic "test: lose Home"
    }
    if r.code == 87 then exit 0
    if r.code == 88 then panic "test: replace Home"
  }""").replace(start, start + """
  if let t = c.tree then {
    assert load u64 t.bytes 0 == 0
    assert load u64 t.bytes host.PICTURE == 0
    c.tree = Some t
  } else panic "test: missing inspection Memory"
  if fail_next != 0 then {
    fail_next = fail_next - 1
    commit fail_next
    if fail_next == 0 then {
      print "test: initial exit before presentation\\n"
      exit 0
    }
    panic "test: replacement failed"
  }""") + "\npersist fail_next int\n")
    # Keep the G supervisor between attempts long enough to close a
    # second client after both loans returned, before requesting a retry.
    supervisor = tree / "sys/desktop/root.g"
    hook = "    first = false"
    assert supervisor.read_text().count(hook) == 1
    supervisor.write_text(supervisor.read_text().replace(hook, """
    print "test: between attempts\\n"
    select { until (monotime () + 2000000000) => { } }
""" + hook))
    # Seed once in the edited display program's own default store.
    home = tree / "sys/home.g"
    home.write_text(home.read_text().replace("    data.begin ()", """    data.begin ()
    if !seeded then {
      assert data.say data.MAIN "prior conversation" "" == 2
      seeded = true
      commit seeded
    }""") + "\npersist seeded bool\n")
    (tree / "system.g").write_text("""fn main ready wchan int = {
  bedrock sys.platform.BEDROCK
  let tx, rx = channel int
  let _ = try spawn cell helper tx
  assert try recv rx == 1
  sys.garden.main ready
}

fn helper tx wchan int = {
  try send tx 1
  var count = 0
  loop {
    count = count + 1
    print "headless tick " count "\\n"
    select { until (monotime () + 250000000) => { } }
  }
}
""")
    app = (ROOT / "src/tests/clicker.g").read_text().replace("4000000000 +", "400000000000 +")
    # A stale scene from the same slot cannot satisfy the next visit.
    app = app.replace('for c in "none" { push t c }', """digits t (revision ())
    for c in " at " { push t c }
    digits t (visits - 1000)""")
    (tree / "editor.g").write_text(app.replace("  let ring =", """  let child = try spawn prog plain.child ()
  assert try await child == 0
  visits = visits + 1
  commit visits
  print "edition " (revision ()) " visit " visits "\\n"
  visits = visits + 1000
  let ring =""") + "\npersist visits int\nfn revision -> int = 1\n")
    (tree / "plain.g").write_text("""fn child = { }

fn main = {
  let task = try spawn prog child ()
  assert try await task == 0
  print "plain exit\\n"
}

fn writer out wchan int = {
  drop out
  main ()
}
""")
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
        return app_jobs(log())

    def counter():
        ticks = re.findall(r"headless tick (\d+)", log())
        return int(ticks[-1]) if ticks else 0

    def check_counter(before):
        # A tick during the restart says nothing about progress after it.
        tick = counter()
        eventually(lambda: counter() > tick, "counter after replacement")
        assert cell_records(name)["#system#2"] == before["#system#2"]
        print("counter", before["#system#2"], tick, "->", counter(), flush=True)

    def loans(records):
        held = garden("caps", str(records["#system"][0]))
        gateway = garden("caps", str(records["#gateway"][0]))
        home = garden("caps", str(records["#display"][0]))
        assert "Input READ," in home and "Input WRITE," in gateway, (home, gateway)
        assert "Input " not in held and "Input WRITE" not in home, (held, home)
        result = {}
        for kind in ("Display", "Memory"):
            loan = re.search(rf"slot (\d+): {kind} READ\|WRITE\|TRANSFER, object (\d+), [^\n]+, lent", held)
            assert loan, held
            borrowed = rf": {kind} READ\|WRITE, object {loan[2]}, [^\n]+, borrowed"
            if kind == "Memory":
                assert f"Memory READ, object {loan[2]}," in gateway, gateway
                borrowed += r", \d+ bytes, mapped at "
            assert re.search(borrowed, home), home
            result[kind] = loan.groups()
        return result

    def replace():
        before = cell_records(name)
        lent = loans(before)
        retired = log().count("its client is gone")
        marker = "desktop: replacement compositor presented its first frame"
        count = log().count(marker)
        garden("input", "key 88 down", "key 88 up")
        if "closing" in before:
            eventually(lambda: log().count("test: between attempts") > count, "loans returned")
            garden("stop", "-w", "5", str(before["closing"][0]))
            assert log().count(marker) == count
        eventually(lambda: log().count(marker) > count, "replacement presentation")
        assert log().count("test: replace Home") > count
        assert log().count("its client is gone") > retired, log()[-2500:]
        conversation()
        # Home starts its link cell after its first frame.
        eventually(lambda: before.keys() - {"closing"} <= cell_records(name).keys(), "cells after replacement")
        after = cell_records(name)
        assert loans(after) == lent
        for label, identity in before.items():
            if label == "closing":
                assert label not in after
            elif label == "notes" or label.startswith("#display"):
                assert after[label] != identity, (label, before, after)
            else:
                assert after[label] == identity, (label, before, after)
        check_counter(before)
        print("Home replaced", before["#display"], after["#display"],
              "clipboard", after["#clipboard"], "loans", lent, flush=True)
        return after

    def end_session(key):
        pid = int((BUILD / (name + ".pid")).read_text())
        garden("input", f"key {key} down", f"key {key} up")

        def stopped():
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return True
            return False

        eventually(stopped, "desktop shutdown")
        return log()

    def clipboard():
        def shown(text):
            def check():
                scene = garden("tree")
                return f'"{text}"' in scene and ('"garden"' in scene) == (text == "garden")
            eventually(check, f"Home composer showing {text!r}")

        def focus():
            show_home(garden)
            shown("Let's make something")
            # Click inside the field. Typing can focus it implicitly, pasting cannot.
            garden("input", "move 1096 744", "down left", "up left")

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
        assert any(f"cell/{live[0]}/node/" in row and f'"clicked: {revision} at {visit}"' in row
                   for row in garden("tree").splitlines()), out
        assert re.search(r"pin app/notes: [0-9a-f]{64}$", garden("binaries"), re.M)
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
        assert "cell 1: #system#2," in cells, cells
        assert "refuses to pause" in garden("pause", "1", ok=False)
        for role in ("#system", "#gateway", "#clipboard", "#gpu", "source", "vault", "#display"):
            slot = re.search(r"cell (\d+): " + re.escape(role) + ",", cells)
            assert slot, cells
            caps = garden("caps", slot[1])
            if role == "#gateway":
                assert "Instance READ," in caps and "Input WRITE," in caps, caps
            else:
                assert "Instance" not in caps, (role, caps)
            assert "refuses to pause" in garden("pause", slot[1], ok=False)
        for reserved in ("source", "#system", "#gateway", "gateway", "#clipboard", "clipboard",
                         "#gpu", "vault", "/garden/_build/apps/init.bin", "/garden/_build/apps/home.g.bin",
                         "/garden/_build/programs/sys/home/drawings.g.bin", "/garden/_build/apps/fs.g.bin"):
            garden("start", one, reserved, ok=False)
            garden("retire", reserved, ok=False)
        garden("good", ok=False)
        garden("roots", ok=False)
        clipboard()
        assert jobs() == 0
        # The editor prepares one child. Both must remain usable across
        # display recovery without linking or looking them up again.
        launch(one, 1, 1)
        exported = Path(garden("src", "build", "editor.main").strip().splitlines()[-1])
        assert exported.stat().st_size and jobs() == 2
        launch(one, 1, 2)
        assert jobs() == 2
        garden("src", "open", "main", "edit")
        garden("src", "put", "edit", "editor", stdin="fn revision -> int = 2\n")
        garden("src", "commit", "edit", "Revision two")
        two = garden("src", "hash", "main", "editor.main").split()[1]
        assert one != two
        before = cell_records(name)
        cell = launch(two, 2, 3)
        after = cell_records(name)
        assert before["notes"] != after["notes"]
        for label in ("#display", "#clipboard", "#system#2"):
            assert before[label] == after[label]
        check_counter(before)
        assert "is paused" in garden("pause", cell)
        assert "is running" in garden("resume", cell)
        assert jobs() == 3
        pin = re.search("pin app/notes: .*", garden("binaries"))[0]
        garden("src", "open", "main", "broken")
        garden("src", "put", "broken", "editor", stdin="fn revision -> int = false\n")
        failed = garden("src", "build", "editor.main", "broken", ok=False)
        assert "bool" in failed and "int" in failed, failed
        garden("src", "abort", "broken")
        missing = "ed" * 32
        refused = garden("start", missing, "notes", "client", ok=False)
        assert missing in refused and "no checked local program" in refused, refused
        assert jobs() == 3
        assert f"cell {cell}: notes, " in garden("cells")
        assert pin in garden("binaries").splitlines()
        assert "(-7)" in garden("retire", "notes", ok=False)
        garden("start", one, "closing", "client")
        # Keep this client alive on scene closure until we explicitly stop it.
        # The other client is allowed to fault on its closed scene reader.
        closing = cell_records(name)["closing"][0]
        assert "is paused" in garden("pause", str(closing))
        after = replace()
        wait("edition 2 visit 4\n")
        slot = after["notes"][0]
        eventually(lambda: any(f"cell/{slot}/node/" in row and '"clicked: 2 at 4"' in row
                               for row in garden("tree").splitlines()), "reconnected notes scene")
        assert jobs() == 3
        garden("collect")
        garden("src", "export", tree)
        garden("halt")
        boot(desktop)
        cell = launch(two, 2, 5)
        assert jobs() == 0
        subprocess.run(["node", "host/macos/profile.mjs", BUILD / (name + ".vault"), secret],
                       cwd=ROOT, check=True, timeout=20)
        garden("stop", cell)
        garden("retire", "notes")
        launch(two, 2, 1)
        assert jobs() == 0
        assert "exited with 0" in garden("start", "-w", "5", "plain.main", "plain")
        # An unused client peer is dropped. A typed writer receives only SEND.
        for entry in ("plain.main", "plain.writer"):
            assert "exited with 0" in garden("start", "-w", "5", entry, "plain", "client")
        ended = end_session(87)
        assert "cell 0: exit 0:" in ended and "cell 11: exit 0:" in ended, ended[-2500:]
        assert ended.count("is Home: the Display and the Input") == 1
        boot(desktop)
        failed = end_session(68)
        assert "test: replacement failed" in failed and "cell 11: exit 1:" in failed, failed[-2500:]
        assert failed.count("is Home: the Display and the Input") == 2
        assert "replacement compositor presented" not in failed
        # The failed replacement left the next initial owner a clean early exit.
        early = garden("boot", "offscreen=1", "network=0", "buildport=0", desktop, ok=False)
        assert "test: initial exit before presentation" in early, early[-2500:]
        assert "init: G root ready" not in early and "cell 11: exit 1:" in early, early[-2500:]
        print("Intentional exit, stale reply, failed replacement and early exit passed", flush=True)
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
        text = gateway.read_text()
        hook = "fn main boots rchan Boot = {"
        assert text.count(hook) == 1
        gateway.write_text(text.replace(hook, hook + '\n  print "alternate gateway\\n"'))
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
