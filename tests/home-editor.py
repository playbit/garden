#!/usr/bin/env python3
"""Exercise Home guest builds, draft previews and targeted runtime restarts."""
from pathlib import Path
import argparse
import json
import os
import re
import runpy
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import uuid

from compiler_checks import app_jobs, no_compiler
from portbench import DONE, record, send
from desktop.recovery import HOME, caption_menu, cell_records, select_window, show_home, wait, wait_fullscreen

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
sys.path.insert(0, str(ROOT / "tools/sharing"))
from home_clipboard import Clipboard


APP = """persist visits int

fn main startup std.start.Grants = {
  use std.ui
  visits = visits + 1
  commit visits
  print "banner visits " visits "\\n"
  var grants = startup
  var w = ui.window (ref grants)
  ui.frame (ref w) {
    ui.box { w = ui.FILL, h = ui.FILL, pad = 24, color = 0x3C003BF039803680 } {
      ui.text "Morning sky" 0x3C00000000000000
    }
  }
  loop { ui.handle (try recv w.inbox) }
}
"""


def exercise(profile, shots, home):
    name = "ed" + uuid.uuid4().hex[:8]
    os.environ["GARDEN_PROFILE"] = str(profile)
    disk = profile / "disk.img"
    with disk.open("xb") as f:
        f.truncate(1024 << 20)
    link = BUILD / (name + ".store.img")
    console = BUILD / (name + ".console")
    clipboard = Clipboard(BUILD, False)

    def garden(op, *args, stdin=None):
        r = subprocess.run([BUILD / "garden", op, "-n", name, *args], cwd=ROOT,
                           input=stdin, text=True, capture_output=True, timeout=600 if op == "stage" else 150)
        assert r.returncode == 0, (op, args, r.stdout, r.stderr)
        return r.stdout

    def locate(label, first=False, column=None):
        pattern = (r' visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                   + re.escape(label) + '"')
        hits = re.findall(pattern, garden("tree"))
        if column:
            hits = [h for h in hits if column[0] <= float(h[0]) < column[1]]
        if hits:
            x, y, w, h = map(float, hits[0 if first else -1])
            return round(x + w / 2), round(y + h / 2)

    def click(label, first=False, column=None):
        x, y = wait(lambda: locate(label, first, column), label)
        garden("input", f"move {x} {y}", "down left", "up left")
        time.sleep(.12)

    def replace(text):
        garden("input", "key 125 down", "key 30 down", "key 30 up", "key 125 up")
        for i in range(0, len(text), 250):
            clipboard.paste(name, text[i:i + 250])
            time.sleep(.2)
        wait(lambda: locate("Save draft"), "an edited field")

    tree = profile / "src"
    if home:
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    elif shots:
        tree.mkdir()
        for file in ("prelude.g", "sys.g", "std.g"):
            shutil.copy(ROOT / "src" / file, tree)
        shutil.copytree(ROOT / "src/std", tree / "std")
        (tree / "banner.g").write_text(APP)
    else:
        fixture = runpy.run_path(str(ROOT / "tests/source-runtime.py"))
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
        (tree / "probe.g").write_text(fixture["APP"])
        (tree / "witness.g").write_text(fixture["APP"].replace("runtime visit", "peer visit"))
        runtime = (tree / "sys/runtime.g").read_text()
        edited = runtime[:runtime.index("fn memcpy")] + fixture["EDIT"] + runtime[runtime.index("fn memset"):]

    def boot():
        garden("boot", "offscreen=1", "service=0", "network=0", "compositor=0",
               "gateway=1", "source=2", "home=3", "gpu=4", "clipboard=5",
               "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin",
               "_build/apps/source.bin", "_build/apps/home.g.bin",
               "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin")

    def edit_frame():
        click("Source", column=(0, 256))
        click("sys")
        # Use the namespace list below the columns. Both entries can
        # fall below the clipped part of the top browser.
        click("home", column=(280, 630))
        click("frame", column=(280, 630))
        click("Edit namespace...")

    def manager():
        home.mkdir(parents=True, exist_ok=True)
        options = ["offscreen=1", "service=0", "network=0"]
        garden("boot", *options, "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")
        garden("src", "import", tree)
        base = (tree / ".base").read_text().strip()
        garden("src", "merge", "upstream", base)
        garden("src", "abort", "mirror")
        root = garden("src", "hash", base, "sys.garden.main").split()[0]
        assert root in garden("stage", root)
        garden("activate", root)
        wait(lambda: "current copied to good" in console.read_text(errors="replace"), "confirmed desktop")
        artwork = garden("blob", "put", "-", stdin="irises").strip()
        roots = garden("roots")
        assert roots.count("root " + root) == 3, roots
        garden("load", "_build/tests/ui_demo.g.bin", "client")
        wait(lambda: locate("Name"), "outer demo")
        show_home(garden)
        edit_frame()
        click("const BAR int = 24")
        garden("shot", "-f", home / "before.png")
        for key in (107, 14, 14, 4, 7):  # End, delete 24, type 36.
            garden("input", f"key {key} down", f"key {key} up")
        click("Save draft")
        wait(lambda: locate("Draft saved."), "saved manager")
        assert garden("src", "diff", "main", "home-main").strip() == "~ sys.home.frame.BAR"
        before = cell_records(name)
        garden("shot", "-f", home / "saved.png")
        offset = console.stat().st_size
        start = time.monotonic()
        click("Run")
        # Allow the compiler's 120-second job limit plus the usual UI wait.
        wait(lambda: cell_records(name).keys() - before.keys(), "inner Home", timeout=150)
        after = cell_records(name)
        added, = after.keys() - before.keys()
        assert added.startswith("preview-") and before.items() <= after.items()
        slot, incarnation = after[added]
        # The preview gets its own caption and controls, inside a rail tile.
        outer = before[HOME][0]

        def preview():
            return re.search(rf"cell/{slot}/node/\d+ box at (\d+),(\d+) 44x36 visible", garden("tree"))

        wait(preview, "inner + button")
        seconds = time.monotonic() - start
        jobs = app_jobs(console.read_bytes()[offset:].decode(errors="replace"))
        print(f"Confirmed {root}, preview in {seconds:.3f} s, compiler jobs {jobs}", flush=True)
        assert jobs == 1
        caps = garden("caps", str(slot))
        assert not re.search(r": (Instance|Display|Input|Cell) ", caps), caps
        assert caps.count(": Channel ") == 2, caps  # scene writer and reader
        # The first frame may arrive while the rail slides into view.
        # Wait for the outer and inner caption heights (32 + 44).
        def settled():
            button = preview()
            return button if button and int(button[2]) == 32 + 44 else None

        button = wait(settled, "settled preview")
        x, y = map(int, button.groups())
        assert re.search(rf"cell/{outer}/node/\d+ box at \S+ 24x32 visible", button.string)
        garden("input", f"move {x + 20} {y + 18}", "down left", "up left")
        click("Notes")
        wait(lambda: locate("The picture of Notes"), "sample window")
        garden("shot", "-f", home / "after.png")
        select_window(garden, "Project Tools")
        wait_fullscreen(garden)
        click("Source", column=(0, 256))
        wait(lambda: locate("Edit prelude..."), "outer Source browser")
        assert cell_records(name) == after and garden("roots") == roots
        # Only the operator can retire a cell on this desktop.
        garden("stop", str(slot), str(incarnation))
        wait(lambda: cell_records(name) == before and not preview(), "preview retirement")
        assert locate("Edit prelude...")

        # Commit the previewed draft through Home. The operator resolves
        # the requested entry on this same installation before approval.
        edit_frame()
        wait(lambda: locate("const BAR int = 36"), "saved bar height")
        click("Commit draft...")
        click("Commit")
        wait(lambda: "Edit source in Home" in garden("src", "log", "main"), "Home commit")
        revision = garden("src", "log", "main").split()[0]
        assert garden("src", "diff", base, revision).strip() == "~ sys.home.frame.BAR"
        click("Source", column=(0, 256))
        click("Use this system on…")
        wait(lambda: locate(revision), "reviewed commit")
        click("Cancel")
        wait(lambda: locate("Use this system on…"), "cancel without further input")
        click("Use this system on…")
        wait(lambda: locate(revision), "reviewed commit after reopening")
        garden("shot", "-f", home / "choice.png")
        click("This instance", column=(280, 920))
        wait(lambda: "Requested local review" in garden("tree"), "local review")
        click("Close", column=(280, 920))
        wait(lambda: locate("Use this system on…"), "dismiss without further input")
        assert garden("roots") == roots
        review = garden("roots", "home")
        assert "Home requests sys.garden.main at commit " + revision in review
        candidate, approval = re.search(r"garden: stage ([0-9a-f]{64}) (if=[0-9a-f]{64})", review).groups()
        assert candidate != root and candidate in garden("stage", candidate, approval)
        prepared = garden("roots")
        assert f"trial: root {candidate}" in prepared and f"current: root {root}" in prepared
        build, approval = re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", prepared).groups()
        assert f"committed {build} for next boot" in garden("choose", build, approval)
        assert cell_records(name) == before
        assert f"good: root {root}, attempts 0 (running)" in garden("roots")
        print("Chose", candidate, "at", revision, "while the original Home ran", flush=True)

        def change_draft(old, key):
            edit_frame()
            click(f"const BAR int = {old}")
            for k in (107, 14, key):  # End, replace the last digit.
                garden("input", f"key {k} down", f"key {k} up")
            click("Save draft")
            wait(lambda: locate("Draft saved."), "newer draft")

        # Continue editing on A. B is already selected and immutable.
        change_draft(36, 8)  # 37
        assert "const BAR int = 37" in garden("src", "show", "home-main", "sys.home.frame.BAR")
        garden("halt")

        def check_bar(height, digest, first=True):
            wait(lambda: "init: G root ready" in console.read_text(errors="replace"), "confirmed boot")
            log = console.read_text(errors="replace")
            assert ("current copied to good" in log) == first, log
            assert f"{digest} in slot current" in log and no_compiler(log), log
            assert garden("blob", "read", artwork).strip() == "irises"
            slot = cell_records(name)[HOME][0]
            bar = rf"cell/{slot}/node/\d+ box at \d+,0 {height}x{height + 8} visible"
            assert re.search(bar, garden("tree"))
            garden("shot", "-f", home / f"installed-{height}.png")

        # Only a power-on selects the new bar. Write personal data and
        # leave a newer draft behind on that desktop.
        garden("boot", *options, "buildport=0")
        check_bar(36, candidate)
        show_home(garden)
        change_draft(37, 9)  # 38
        draft = garden("src", "hash", "home-main")
        assert draft != garden("src", "hash", "main")
        click("Close")
        garden("input", "move 1096 744", "down left", "up left")
        for key in (23, 19, 23, 31, 28):  # iris, Enter
            garden("input", f"key {key} down", f"key {key} up")
        wait(lambda: "thread 2:" in garden("thread", "list"), "new conversation")
        message = "Person: About sys.home.frame: iris"
        assert message in garden("thread", "read", "2")
        garden("halt")

        # Reopen B before deliberately returning to A. Neither launch
        # can recover a changed data binding by asking the compiler.
        garden("boot", *options, "buildport=0")
        check_bar(36, candidate, first=False)
        assert message in garden("thread", "read", "2")
        assert garden("src", "hash", "home-main") == draft
        garden("halt")
        garden("boot", *options, "buildport=0", "system=previous")
        check_bar(24, root)
        show_home(garden)
        assert message in garden("thread", "read", "2")
        assert garden("src", "log", "upstream").split()[0] == base
        assert garden("src", "log", "main").split()[0] == revision
        assert "const BAR int = 36" in garden("src", "show", "main", "sys.home.frame.BAR")
        assert garden("src", "hash", "home-main") == draft
        edit_frame()
        wait(lambda: locate("const BAR int = 38"), "unfinished edit on the previous desktop")
        garden("shot", "-f", home / "returned-draft.png")
        print("Offline return to 24 kept the newer conversation, committed 36 and draft 38", flush=True)

    def preview():
        shots.mkdir(parents=True, exist_ok=True)

        def shot(label):
            garden("shot", "-f", shots / (label + ".png"))

        def front_home():
            select_window(garden, "Home")

        def select_banner():
            click("Source", first=True)
            # The instance list, window title and Running also say banner.
            # Pick its namespace in the 1280x800 offscreen Source browser.
            wait(lambda: locate("Edit prelude..."), "Source browser")
            click("banner", column=(540, 800))

        def edit():
            select_banner()
            click("Edit namespace...")
            wait(lambda: locate("Commit draft..."), "saved namespace")

        def save(text):
            replace(text)
            click("Save draft")
            wait(lambda: locate("Draft saved."), "namespace save")

        def race():
            # Queue a second writer during guest compilation. The CLI's
            # preliminary ping cannot take a turn inside a selected START.
            with socket.socket(socket.AF_UNIX) as sock:
                sock.settimeout(120)
                sock.connect(str(BUILD / (name + ".sock")))
                msg = b"Move main"
                commit = struct.pack("<III36x72s1256x", 10, 0, len(msg), b"peer")
                send(sock, 22, commit + msg)  # AGENT_SOURCE, SOURCE_COMMIT
                while True:
                    kind, body = record(sock)
                    if kind == DONE:
                        assert struct.unpack("<IIq", body) == (22, 0, 0)
                        break
                    assert kind == 115, (kind, body)

        def launch(expect, jobs, competing=False):
            before = cell_records(name)
            offset = console.stat().st_size
            x, y = wait(lambda: locate("Run"), "Run")
            start = time.monotonic()
            garden("input", f"move {x} {y}", "down left", "up left")
            if jobs:
                wait(lambda: b"native: build " in console.read_bytes()[offset:], "compiler job")
            if competing:
                assert b"banner visits" not in console.read_bytes()[offset:]
                race()
            elif jobs:
                # A normal CLI probe queues behind the cold build.
                garden("tree")
            if jobs is not None:
                wait(lambda: b"banner visits 1" in console.read_bytes()[offset:], "fresh client")
            else:
                wait(lambda: expect in garden("tree"), "Home diagnostic")
            after = cell_records(name)
            assert before.items() <= after.items()
            if jobs is None:
                assert after == before
            else:
                added, = after.keys() - before.keys()
                assert added.startswith("preview-")
                # Match the new client even when its tile is offscreen
                # or another preview shows the same text.
                slot, _ = after[added]
                pattern = rf'cell/{slot}/node/\d+ glyph-run [^\n]*"{re.escape(expect)}"'
                wait(lambda: re.search(pattern, garden("tree")), expect)
            seconds = time.monotonic() - start
            count = app_jobs(console.read_bytes()[offset:].decode(errors="replace"))
            print(f"{expect} in {seconds:.3f} s, compiler jobs {count}", flush=True)
            assert count == (jobs or 0)
            if jobs is not None:
                assert "pin app/" + added not in garden("binaries")
                return added

        print(garden("run", "banner.main", "main", "client"), flush=True)
        wait(lambda: locate("Morning sky"), "original")
        front_home()
        garden("src", "open", "main", "peer")
        garden("src", "put", "peer", "banner", stdin=APP.replace("Morning sky", "Other branch"))
        edit()
        sunset = APP.replace("Morning sky", "Sunset").replace("3BF039803680", "360038003BF0")
        save(sunset)
        shot("saved")
        first_preview = launch("Sunset", 1, competing=True)
        assert "Other branch" in garden("src", "show", "main", "banner.main")
        assert "Sunset" in garden("src", "show", "home-main", "banner.main")
        assert "pin app/banner.main@main:" in garden("binaries")
        # Raise the original, then the preview. Both are managed windows.
        label = wait(lambda: re.search(r'visible [^\n]*"(banner preview [^"]+)"', garden("tree")),
                     "preview title")[1]
        select_window(garden, "banner")
        select_window(garden, label)
        wait(lambda: locate("Sunset") and locate("Morning sky"), "both windows")
        shot("alongside")
        caption_menu(garden)
        click("Inspect Cell")
        wait(lambda: locate("Show Source"), "preview inspector")
        edit()
        save(sunset.replace('"Sunset"', "77"))
        launch("E008 banner.main", None)
        shot("diagnostic")
        # The running preview still refers to the tree before this edit.
        click("Close")
        click(label, column=(0, 280))
        click("Show Source")
        wait(lambda: locate("Close"), "read-only namespace")
        source = garden("tree")
        assert r'ui.text \"Sunset\"' in source and "ui.text 77" not in source
        assert re.search('"' + label.split()[-1][:6] + '[a-zA-Z0-9]{37,38}"', source)
        shot("source")
        click("Close")
        edit()
        save(sunset.replace("Sunset", "Afterglow"))
        launch("Afterglow", 1)
        shot("fixed")
        front_home()
        edit()
        # The preview needs no persistent app pin, even during START.
        listing = garden("binaries")
        original = re.search(r"pin app/banner.main@main: ([0-9a-f]{64})", listing)[1]
        free = 64 - int(re.search(r", (\d+) pins", listing)[1])
        for i in range(free):
            garden("pin", f"reserved-{i}", original)
        assert ", 64 pins" in garden("binaries")
        launch("Afterglow", 0)
        assert ", 64 pins" in garden("binaries")
        for i in range(free):
            garden("unpin", f"reserved-{i}")
        garden("halt")
        boot()
        edit()
        assert "Afterglow" in garden("tree")
        shot("restart")
        launch("Afterglow", 0)
        front_home()
        edit()
        garden("src", "put", "home-main", "banner", stdin="const NEW int = 1\n")
        launch("no longer matches", None)
        assert "Other branch" in garden("src", "show", "main", "banner.main")
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "garden_run", "arguments": {"program": "banner.main", "client": True}}}
        result = json.loads(garden("mcp", "graph", stdin=json.dumps(request) + "\n"))
        assert result["result"]["structuredContent"]["label"] == "banner.main@main", result
        wait(lambda: '"Other branch"' in garden("tree"), "MCP run at the moved ref")
        wait(lambda: b"banner visits 2" in console.read_bytes(), "original data after restart")
        # The ordinary program-page Run still replaces that named client.
        previous = cell_records(name)["banner.main@main"]
        click("Close")
        front_home()
        select_banner()
        click("Run")
        wait(lambda: b"banner visits 3" in console.read_bytes(), "program-page Run")
        assert cell_records(name)["banner.main@main"] != previous
        # Reuse the exact preview label as an ordinary named start.
        # Its committed visit must have disappeared on last close.
        offset = console.stat().st_size
        code = garden("src", "hash", "main", "banner.main").split()[1]
        garden("start", code, first_preview, "client")
        wait(lambda: b"banner visits 1" in console.read_bytes()[offset:], "disposable preview data")
        print("The preview label reopened with empty data", flush=True)

    link.symlink_to(disk)
    try:
        if home:
            manager()
            return
        boot()
        if shots:
            garden("src", "import", tree)
            preview()
            return
        # A draft opened before the first import has no base commit.
        garden("src", "open", "main", "home-main")
        garden("src", "import", tree)
        for app in ("probe.main", "witness.main"):
            garden("start", garden("src", "hash", "main", app).split()[1], app + "@main")
        before = cell_records(name)
        wait(lambda: b"runtime visit 1 byte 103" in console.read_bytes(), "original copy")
        # Use only the UI for editing, building, selecting and starting.
        click("probe", first=True)
        click("Edit runtime...")
        wait(lambda: locate("Build runtime"), "runtime editor")
        replace("fn memcpy = {\n")
        click("Build runtime")
        wait(lambda: "E001" in garden("tree"), "syntax diagnostic")
        assert cell_records(name) == before
        replace(edited)
        offset = console.stat().st_size
        click("Build runtime")
        click("Restart cell")
        wait(lambda: b"runtime visit 2 byte 71" in console.read_bytes(), "edited copy")
        built = console.read_bytes()[offset:]
        assert built.count(b"native: runtime") == 1 and built.count(b"native: build ") == 1
        assert b"cc-service: build " not in built
        offset = console.stat().st_size
        wait(lambda: b"peer visit 1 byte 103" in console.read_bytes()[offset:], "peer copy")
        after = cell_records(name)
        assert after["probe.main@main"] != before["probe.main@main"]
        for label in before.keys() - {"probe.main@main"}:
            assert before[label] == after[label]
        print("Home restarted only probe with its committed count and new memcpy", flush=True)

        # std.ui has children and is larger than a single field or a gateway message.
        click("Source", first=True)
        click("std")
        garden("input", "move 376 590", "wheel 0 -800")
        click("ui")
        click("Edit namespace...")
        wait(lambda: locate("Next"), "paged editor")
        comment = "-- Edited in Home."
        clipboard.paste(name, comment + "\n")
        wait(lambda: locate("Save draft"), "edited first page")
        click("Next")
        click("Previous")
        wait(lambda: locate(comment), "first page after returning")
        click("Save draft")
        wait(lambda: locate("Draft saved."), "namespace save")
        click("Commit draft...")
        click("Commit")
        wait(lambda: "Edit source in Home" in garden("src", "log", "main"), "committed namespace")
        exported = profile / "export"
        garden("src", "export", "main", exported)
        for f in tree.rglob("*.g"):
            path = f.relative_to(tree)
            expected = f.read_bytes()
            if str(path) == "std/ui.g":
                expected = (comment + "\n").encode() + expected
            assert (exported / path).read_bytes() == expected, path
        print("Only std.ui changed on main, including across pages and child namespaces", flush=True)

        click("Source", first=True)
        click("Edit prelude...")
        wait(lambda: locate("Commit draft..."), "root editor")
        clipboard.paste(name, "-- A concurrent edit must win.\n")
        wait(lambda: locate("Save draft"), "edited prelude")
        garden("src", "put", "home-main", "probe", stdin="const FRESH int = 88\n")
        click("Save draft")
        wait(lambda: "no longer matches" in garden("tree"), "stale draft refusal")
        assert garden("src", "diff", "main", "home-main").strip() == "+ probe.FRESH"
        print("Stale prelude edit refused, concurrent edit retained", flush=True)
        click("Discard edits")

        # Another draft moves the branch and edits the same definition.
        # The preview must show the work in home-main alone.
        garden("src", "open", "main", "peer")
        garden("src", "put", "peer", "probe", stdin="const PEER int = 12\nconst FRESH int = 13\n")
        garden("src", "commit", "peer", "Concurrent change")
        click("Edit prelude...")
        click("Commit draft...")
        wait(lambda: locate("Commit"), "review against draft base")
        preview = garden("tree")
        assert "+ probe.FRESH" in preview and "probe.PEER" not in preview
        click("Commit")
        wait(lambda: "pending merge" in garden("tree"), "saved merge session")
        assert "probe.FRESH" in garden("src", "conflicts", "home-main")
        click("Close")
        click("Edit prelude...")
        wait(lambda: "pending merge" in garden("tree"), "reopened merge session")
        print("Review excluded peer edits and Home reported the saved merge", flush=True)
    finally:
        try:
            if (BUILD / (name + ".pid")).exists():
                garden("halt")
        finally:
            link.unlink(missing_ok=True)
            clipboard.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--preview", type=Path, help="run the desktop draft walkthrough and save screenshots here")
    mode.add_argument("--home", type=Path, help="preview, commit, choose and return to the installed Home, saving screenshots here")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        exercise(Path(temp), args.preview, args.home)
