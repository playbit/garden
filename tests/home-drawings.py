#!/usr/bin/env python3
"""Use real pointer and keyboard input to manage named drawings in Home."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

from compiler_checks import app_jobs
from edr import png

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
sys.path.insert(0, str(ROOT / "tools/sharing"))
from home_clipboard import Clipboard
from desktop.recovery import caption_menu, select_window, show_home

NAME = "draw" + uuid.uuid4().hex[:8]
CONSOLE = BUILD / (NAME + ".console")
HOME = "_build/programs/sys/home/drawings.g.bin"
# The memory that Garden.app gives its machine.
MEMORY = "mem=2048"


def garden(op, *args):
    return subprocess.check_output([BUILD / "garden", op, "-n", NAME, *args],
                                   cwd=ROOT, text=True, timeout=600 if op == "stage" else 120)


def wait_console(marker, timeout=155):
    # The gateway can answer before a child has compiled. Allow init's
    # 150-second build deadline before polling the scene.
    deadline = time.monotonic() + timeout
    while True:
        log = CONSOLE.read_text(errors="replace")
        if marker in log:
            return
        assert ": fault:" not in log and time.monotonic() < deadline, (marker, log[-2000:])
        time.sleep(.1)


def boot(launcher=HOME, *extra, fs="_build/apps/fs.g.bin", llm=()):
    garden("boot", "offscreen=1", MEMORY, "network=0", "service=0", "home=0", "gateway=1", "source=2", "gpu=3",
           "clipboard=4", "fs=5",
           *(["llm=6"] if llm else []), *extra, launcher, "_build/apps/gateway.g.bin",
           "_build/apps/source.bin", "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin",
           fs, *llm)
    wait_console(f"/garden/{launcher}.files,")


def wait(pattern, timeout=20):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        tree = garden("tree")
        if m := re.search(pattern, tree):
            return m
        time.sleep(.1)
    raise AssertionError((pattern, re.findall(r'"([^"]+)"', tree)[:40]))


def tap(x, y, *before):
    garden("input", *before, f"move {x} {y}", "down left", "up left")
    time.sleep(.15)


def click(label, *before, first=False):
    # The same name can also appear behind the foreground window.
    pattern = (r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
               + re.escape(label) + '"')
    match = wait(pattern)
    surface = match.string.partition(" surface at ")[2]
    hits = re.findall(pattern, surface) or re.findall(pattern, match.string)
    x, y, w, h = map(float, hits[0 if first else -1])
    tap(round(x+w/2), round(y+h/2), *before)


def inspect(label):
    select_window(garden, "My Garden")
    # The outline comes before the file list and any other tile.
    pattern = r'glyph-run at [^\n]*? visible (\d+),(\d{2,}) [^\n]*? "' + re.escape(label) + '"'
    x, y = map(int, wait(pattern).groups())
    tap(x + 6, y + 8)
    wait('"Session"')
    wait('"Open"')


def separate_browser():
    # The second browser starts with the same file in a narrower root.
    # Changing its root and selection leaves My Garden's history alone.
    def title(label):
        wait(r'glyph-run at \d+,8 .*"' + label + '"')

    def selected(label):
        return len(re.findall(r'glyph-run at -?\d+,44 .*"' + label + '"', garden("tree")))

    click("Open in New Window")
    title("Drawings")
    assert selected("Cypress Cove") == 2
    caption_menu(garden)
    click("Open in New Window")
    wait(r'"Drawings \(2\)"')
    # Swap physical W and Z. Only logical Command-W closes the window.
    garden("input", "key 125 down", "key 17 down 122", "key 17 up 122", "key 125 up")
    time.sleep(.2)
    assert '"Drawings (2)"' in garden("tree")
    garden("input", "key 125 down", "key 44 down 119", "key 44 up 119", "key 125 up")
    time.sleep(.2)
    assert '"Drawings (2)"' not in garden("tree") and selected("Cypress Cove") == 2
    select_window(garden, "Drawings")
    click("Summer House")
    click("Up")
    title("Personal")
    assert selected("Cypress Cove") == selected("Summer House") == 1
    caption_menu(garden)
    click("Back")
    title("Drawings")
    caption_menu(garden)
    click("Forward")
    title("Personal")
    click("Reveal in Home")
    assert selected("Summer House") == 2
    caption_menu(garden)
    click("Back")
    assert selected("Cypress Cove") == selected("Summer House") == 1
    select_window(garden, "Personal")
    caption_menu(garden)
    click("Close Window")
    assert selected("Cypress Cove") == 1 and selected("Summer House") == 0
    select_window(garden, "My Garden")


def open_drawing(label):
    inspect(label)
    garden("input", "key 28 down", "key 28 up")
    time.sleep(.2)


def tools():
    show_home(garden)


def leave_home():
    garden("input", "key 29 down", "key 1 down", "key 1 up", "key 29 up")
    time.sleep(.4)
    select_window(garden, "My Garden")


def name(action, text):
    if action == "New Drawing":
        select_window(garden, "My Garden")
        caption_menu(garden)
    click(action + "...")
    wait('"Cancel"')
    codes = {c: n for n, c in enumerate("qwertyuiop", 16)}
    codes.update({c: n for n, c in enumerate("asdfghjkl", 30)})
    codes.update({c: n for n, c in enumerate("zxcvbnm", 44)})
    codes.update({" ": 57, "\n": 28})
    keys = []
    for c in text + "\n":
        if c.isupper():
            keys.append("key 42 down")
        k = codes[c.lower()]
        keys.extend((f"key {k} down", f"key {k} up"))
        if c.isupper():
            keys.append("key 42 up")
    garden("input", *keys)
    time.sleep(.2)


def customize(pin, out):
    caption_menu(garden)
    click("Show Source")
    wait('"Read only"')
    click("sketch.client.radius")
    wait(r'then 3 else drawing.THICK')
    name("Customize", "Pen width")
    wait('"Edit Definition"')
    session = "edit-private-pen-width"
    assert garden("src", "hash", session, "sketch.window.main").split()[0] == pin
    click("Edit Definition")
    wait('"Save Draft"')
    # Paste over the selection just beyond the 254-byte short-field limit.
    code = "fn radius i int -> int = if i == 0 then 1 else if i == 1 then 5 else drawing.THICK"
    text = "-- Private pen study".ljust(254 - len(code), ".") + "\n" + code
    assert len(text) == 255
    garden("input", "key 125 down", "key 30 down", "key 30 up", "key 125 up")
    board = Clipboard(BUILD, False)
    try:
        board.paste(NAME, text)
    finally:
        board.close()
    wait(r'then 5 else drawing.THICK')
    saved = wait(r'"(Sketch   ·   [A-Za-z0-9]+)"').group(1)
    select_window(garden, saved)
    select_window(garden, "Pen width")
    click("Save Draft")
    wait('"Draft saved."')
    assert text in garden("src", "show", session, "sketch.client.radius")
    click("Try Privately...")
    wait('"Try Cypress Bay"')
    garden("shot", "-f", out / "trial-picker.png")
    click("Try Cypress Bay")
    wait('"Trial controls"', timeout=155)
    trial = wait(r'cell/(\d+)/node/\d+ glyph-run [^\n]*"Radius 5"')[1]
    wait(r'cell/(?!' + trial + r'/)\d+/node/\d+ glyph-run [^\n]*"Radius 3"')
    paper = wait(r'cell/' + trial + r'/node/\d+ box at \S+ \S+ visible (\d+),(\d+) \d+x\d+ image')
    x, y = map(int, paper.groups())
    garden("input", f"move {x+60} {y+340}", "down left", f"move {x+160} {y+340}", "up left")
    time.sleep(.25)
    garden("shot", "-f", out / "trial.png")
    click("Discard...")
    click("Cancel")
    wait('"Trial controls"')
    caption_menu(garden)
    click("Close View")
    click("Discard")
    wait('"Try Privately..."')
    assert '"Trial controls"' not in garden("tree")
    select_window(garden, "Pen width")
    caption_menu(garden)
    click("Close Window")
    select_window(garden, saved)
    caption_menu(garden)
    click("Close Window")
    select_window(garden, "Cypress Bay")
    canvas()


def adopt(out, capture):
    # Bring the original opener back after the availability test.
    select_window(garden, "Private Study")
    close_drawing()
    name("New Drawing", "Winter")
    wait('"Radius 3"')
    close_drawing()
    select_window(garden, "My Garden")
    click("Drawings", first=True)
    open_drawing("Cypress Bay")
    canvas()
    select_window(garden, "My Garden")
    click("Sources", first=True)
    click("Pen width")
    click("sketch")
    click("client")
    click("run")
    click("Try Privately...")
    wait('"Try Blank Drawing"')
    click("Cypress Bay")
    click("Try Cypress Bay")
    trial = wait(r'cell/(\d+)/node/\d+ glyph-run [^\n]*"Radius 5"', timeout=155)[1]
    # Mark the trial and the original separately. Move the branch again
    # without changing either open program.
    pattern = r'cell/(\d+)/node/\d+ box at \S+ \S+ visible (\d+),(\d+) (\d+)x\4 image'
    # The pen label can arrive before the compositor has both images.
    deadline = time.monotonic() + 20
    while True:
        pages = [(cell, int(x), int(y), int(side)) for cell, x, y, side in re.findall(pattern, garden("tree"))
                 if int(side) > 500 and int(y) > 0]
        if len(pages) == 2 and pages[0][2:] == pages[1][2:] and any(p[0] == trial for p in pages):
            break
        assert time.monotonic() < deadline, pages
        time.sleep(.1)
    for cell, x, y, side in pages:
        line = 380 if cell == trial else 400
        row = y + line * side // 512
        garden("input", f"move {x+110} {row}", "down left", f"move {x+210} {row}", "up left")
        time.sleep(.25)
    session = "edit-private-pen-width"
    tested = garden("src", "hash", session, "sketch.window.main").split()[0]
    new = "fn radius i int -> int = if i == 0 then 1 else if i == 1 then 6 else drawing.THICK\n"
    subprocess.run([BUILD / "garden", "src", "-n", NAME, "put", session, "sketch.client"],
                   input=new, text=True, check=True)
    click("Update Cypress Bay...")
    wait("Later edits excluded")
    garden("shot", "-f", out / "review-update.png")
    click("Cancel")
    wait('"Radius 3"')
    click("Update Cypress Bay...")
    wait('"Update Session"')
    # A prepared program can still run after the retained source is gone.
    garden("src", "drop", tested)
    assert garden("src", "status", tested).startswith("absent ")
    click("Update Session")
    wait('"Updated drawing"')
    assert garden("src", "status", tested).startswith("on-demand ")
    wait(r'"Radius 5"[\s\S]*"Radius 5"')
    select_window(garden, "Cypress Bay   ·   Private Trial")
    click("Discard...")
    click("Discard")
    wait(r'\A(?![\s\S]*cell/' + trial + r'/node/)')
    select_window(garden, "Cypress Bay")
    canvas()
    expected = capture("updated")
    for line in [380, 400]:
        offset = 3 * (line * 512 + 140)
        assert (expected[offset:offset+3] == b"\xff" * 3) == (line == 380)
    close_drawing()
    select_window(garden, "My Garden")
    click("Desktop", first=True)
    open_drawing("Cove shortcut")
    wait('"Radius 5"')
    assert capture("updated-alias") == expected
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    print("The alias reopened the tested pen with the latest original strokes and no trial marks")


def defaults(out):
    # The tested pen is 5, the draft has moved to 6, main to 4 and
    # the launcher still starts a new, uncustomized drawing with 3.
    live = canvases()
    caption_menu(garden)
    click("Programs and Defaults...")
    click("Make Default for New Drawings...")
    wait('"Make Default"')
    garden("shot", "-f", out / "default-confirm.png")
    click("Cancel")
    wait('"Set Default..."')
    click("Set Default...")
    click("Make Default")
    wait('"Revert Default..."')
    assert canvases() == live
    garden("shot", "-f", out / "default.png")
    garden("halt")
    # This boot has only the volume, no preparation service. Refusing
    # creation must leave the name free and the preference intact.
    boot(HOME, "prog0=/garden/_build/programs/sys/home/drawings/volume.g.bin")
    wait('"My Garden"')
    name("New Drawing", "Spring")
    wait("Could not prepare the default")
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    click("Revert Default...")
    wait('"Revert Default"')
    click("Cancel")
    garden("halt")
    boot()
    wait('"My Garden"')
    name("New Drawing", "Spring")
    wait('"Radius 5"', timeout=155)
    close_drawing()
    open_drawing("Summer House")
    wait('"Radius 3"')
    caption_menu(garden)
    click("Programs and Defaults...")
    click("Revert Default...", first=True)
    click("Revert Default")
    wait('"Set Default..."')
    select_window(garden, "Summer House")
    close_drawing()
    name("New Drawing", "Rain")
    wait('"Radius 3"')
    close_drawing()
    open_drawing("Spring")
    wait('"Radius 5"')
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    print("New drawings followed the tested default across restart and retained their programs after revert")


def review_existing(out, capture):
    # Start with the tested pen available, Original still the default.
    close_drawing()
    name("New Drawing", "Alder")
    wait('"Radius 3"')
    stroke((120, 160), (230, 214))
    original = capture("alder")
    close_drawing()
    name("New Drawing", "Aspen")
    wait('"Radius 3"')
    close_drawing()
    name("New Drawing", "Ash")
    wait('"Radius 3"')
    live = canvases()
    caption_menu(garden)
    click("Programs and Defaults...")
    click("Pen width", first=True)
    click("Review Existing Drawings...")
    wait('"Open · Close first"')
    click("Ash")
    wait('"Update Drawings"')
    click("Alder")
    wait('"Update 1 Drawing"')
    click("Cancel")
    click("Review Existing Drawings...")
    wait('"Update Drawings"')
    click("Alder")
    click("Aspen")
    garden("shot", "-f", out / "review-drawings.png")
    click("Update 2 Drawings")
    wait('"Updated 2 of 2 selected."', timeout=155)
    assert canvases() == live
    click("Done")
    select_window(garden, "Ash")
    close_drawing()
    open_drawing("Alder")
    wait('"Radius 5"')
    assert capture("alder-updated") == original
    stroke((278, 300), (312, 360))
    latest = capture("alder-edited")
    assert latest != original
    close_drawing()
    click("Sketch", first=True)
    click("Revert...", first=True)
    wait("Revert this drawing to Original")
    click("Revert Drawing")
    wait('"Updated 1 of 1 selected."', timeout=155)
    click("Done")
    open_drawing("Alder")
    wait('"Radius 3"')
    assert capture("alder-reverted") == latest
    close_drawing()
    # Use a saved blank as a template after reverting the default.
    # Only its copy should get the tested pen and the new stroke.
    inspect("Aspen")
    caption_menu(garden)
    assert '"Duplicate..."' in garden("tree").partition(" surface at ")[2]
    name("Duplicate", "Birch")
    wait('"Radius 5"')
    stroke((90, 210), (150, 170))
    assert capture("birch") != b"\xff" * (512 * 512 * 3)
    close_drawing()
    open_drawing("Aspen")
    wait('"Radius 5"')
    assert capture("aspen") == b"\xff" * (512 * 512 * 3)
    close_drawing()
    name("New Drawing", "Fern")
    wait('"Radius 3"')
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    print("Reviewed closed drawings independently, kept the live view, latest strokes and default")


def canvases():
    # A change of focus keeps rail order. Include clipped sheets.
    pattern = r'cell/(\d+)/node/\d+ box at \S+ 512x512 [^\n]* image'
    return {int(v) for v in re.findall(pattern, wait(pattern).string)}


def canvas():
    # The leading control identifies the active tile even with two papers visible.
    pattern = (r'box at (\d+),0 24x32 visible [^\n]+\[input\][\s\S]*?'
               r'cell/(\d+)/node/\d+ box at \S+ \S+ visible (\d+),(\d+) 512x512 image')
    until = time.monotonic() + 20
    while time.monotonic() < until:
        if m := re.search(pattern, garden("tree")):
            left, cell, x, y = map(int, m.groups())
            if left + 16 == x:
                return cell, x, y
        time.sleep(.08)
    raise AssertionError("No active drawing")


def close_drawing(*before):
    cell, _, _ = canvas()
    garden("input", *before, "key 125 down", "key 17 down", "key 17 up", "key 125 up")
    wait(r"\A(?![\s\S]*cell/" + str(cell) + "/node/)")


def stroke(*points):
    _, x, y = canvas()
    moves = [f"move {x+a} {y+b}" for a, b in points]
    garden("input", moves[0], "down left", *moves[1:], "up left")
    time.sleep(.1)


def program(tree, name, destination):
    compiled = subprocess.check_output(["gmake", "-s", "runtime-app", f"APP_SRC={tree.relative_to(ROOT)}",
                                        f"APP={name}.main"], cwd=ROOT, text=True)
    path = ROOT / compiled.strip().splitlines()[-1]
    assert path.parent == BUILD and path.name.startswith("runtime-app.")
    try:
        shutil.copyfile(path / "app.bin", destination)
    finally:
        shutil.rmtree(path)


def other_opener(tree):
    # One opaque byte is the width of a bar. A click increments it.
    # No Sketch code, fonts or other assets are needed to open this file.
    home = tree.parent / "home.bin"
    (tree / "probe.g").write_text("""type Counter = rec prefix std.session.Prefix, width byte
type Bar = rec out wchan std.scene.Msg, inbox rchan std.scene.Msg, width byte, edit wchan byte

fn show bar Bar = {
  use std.scene
  var b = bar
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try sendraw b.out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  loop {
    scene.put bytes { id = 1, kind = scene.Box, w = f32 b.width, h = 43, color = 0x3C00338A38173058, flags = scene.NODE_INPUT } ""
    try send b.out (encode scene.Up { kind = scene.MsgPresent })
    loop {
      let m = if let packet = recv b.inbox then packet else return
      if try scene.kind m == scene.MsgPointer then {
        let p = try decode scene.Pointer m
        if p.what == scene.PointerDown && b.width < 255 then break
      }
    }
    b.width = b.width + 1
    try send b.edit b.width
  }
}

fn save s ref std.fs.Session, r std.session.Record, width byte -> std.fs.Token = {
  use std.fs std.session
  let w = fs.replace s r.target r.revision
  assert w.status == fs.Ok
  let wrote, n = fs.write s w.file 0 (encode Counter { session.Prefix { session.VERSION, r.entry }, width })
  assert wrote == fs.Ok && n == session.SIZE + 1
  let saved = fs.close s w.file fs.SYNC (session.request ())
  assert saved.status == fs.Ok
  saved.info.revision
}

fn main request std.open_file.OpenFile = {
  use std.fs std.session std.open_file
  var q = request
  var s = fs.Session { q.grant.tx, q.grant.rx, false }
  let file = fs.lookup (ref s) q.selected.target.file
  let status, r = session.inspect (ref s) file
  assert status == fs.Ok && fs.same r.revision q.selected.revision
  assert std.ap.equal r.entry q.selected.entry
  var body = arr 1 byte
  let read, n = fs.read (ref s) file.file session.SIZE body
  assert read == fs.Ok && n == 1
  assert (fs.close (ref s) file.file 0 { }).status == fs.Ok
  try send q.ready fs.Ok
  var current = r
  let edit, edits = channel byte
  loop {
    select {
      recv q.views view => {
        var v = if let attached = view then attached else return
        let child = try spawn cell show Bar { clone v.out, clone v.inbox, body[0], clone edit }
        try send v.reply open_file.Result { fs.Ok, Some child }
      }
      recv edits value => {
        body[0] = try value
        current.revision = save (ref s) current body[0]
      }
      recv q.saves msg => {
        var check = if let save = msg then save else return
        try send check.reply open_file.Saved { fs.Ok, current.revision }
      }
    }
  }
}
""")
    def bar(width):
        return wait(rf'box at \S+ {width}x43 visible (\d+),(\d+) {width}x43 .*?\[input\]', timeout=155)

    probe = tree.parent / "probe.bin"
    program(tree, "probe", probe)
    library = tree / "std/open_file.g"
    original = library.read_text()
    pins = []
    for text in (original, "-- Same layout, different declaration.\n" + original):
        library.write_text(text)
        garden("src", "import", tree)
        entry, code = garden("src", "hash", "main", "probe.main").split()[:2]
        assert "installed" in garden("src", "add", entry)
        pins.append((entry, code))
    valid, other = pins
    assert valid[0] != other[0] and valid[1] == other[1]
    garden("halt")

    # Seed the private volume under the same launcher label. Leave main
    # pointing at the lookalike for the first open in the real Home.
    (tree / "seed.g").write_text(f"""-- Both launchers use the entry-relative key "disk".
persist disk sys.home.drawings.Disk

fn main = {{
  use std.fs std.session sys.home.look
  var root = try sys.home.drawings.mount ()
  disk = sys.home.drawings.disk
  commit disk
  let status, grant = fs.session (ref root)
  assert status == fs.Ok
  var s = try grant
  let a, original = session.create (ref s) "Drawings/Original" (look.unhex "{valid[0]}") (session.request ())
  let b, _ = session.create (ref s) "Drawings/Other" (look.unhex "{other[0]}") (session.request ())
  assert a == fs.Ok && b == fs.Ok
  let _ = probe.save (ref s) original 137
  print "seeded sessions\\n"
  std.time.sleep 60sec
}}
""")
    program(tree, "seed", home)
    label = str(home.relative_to(ROOT))
    volume = "prog0=/garden/_build/programs/sys/home/drawings/volume.g.bin"
    garden("boot", "offscreen=1", MEMORY, "network=0", "service=0", "gateway=0", "source=1", volume,
           "_build/apps/gateway.g.bin", "_build/apps/source.bin", label)
    wait_console("seeded sessions", 15)
    garden("halt")
    shutil.copyfile(ROOT / HOME, home)
    boot(label, volume, "prog1=/garden/" + str(probe.relative_to(ROOT)))
    wait('"My Garden"')
    caption_menu(garden)
    click("Devices")
    # Both sources are installed, but nothing holds their programs yet.
    wait('"0 of 2 available offline"')
    click("Offline Drawings")
    wait('"Incompatible program"')
    open_drawing("Other")
    wait("The saved program is unavailable")
    open_drawing("Original")
    bar(137)
    garden("halt")

    # Ask the preparation service for the incompatible program first.
    # A failed attempt must leave the destination available.
    boot(label)
    wait('"My Garden"')
    wait_console(f"/garden/{label}.clock,")
    assert app_jobs(CONSOLE.read_text(errors="replace")) == 2  # Volume and clock.
    inspect("Other")
    name("Duplicate", "Counter copy")
    wait("The saved program is unavailable")
    click("Cancel")
    inspect("Original")
    assert "137x43" not in garden("tree")
    name("Duplicate", "Counter copy")
    x, y = map(int, bar(137).groups())
    tap(x + 20, y + 20)
    bar(138)
    garden("input", "key 125 down", "key 17 down", "key 17 up", "key 125 up")
    wait(r'\A(?![\s\S]*box at \S+ 138x43 )')
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    garden("halt")
    boot(label)
    wait('"My Garden"')
    assert garden("src", "status", valid[0]).startswith("installed ")
    assert garden("src", "hash", "main", "probe.main").split()[0] == other[0]
    open_drawing("Original")
    bar(137)
    open_drawing("Counter copy")
    bar(138)
    assert ": fault:" not in CONSOLE.read_text(errors="replace")
    print("Home duplicated a closed counter, reopened both values offline and refused the same-code lookalike")
    library.write_text(original)
    (tree / "seed.g").unlink()
    (tree / "probe.g").unlink()


def run(out, tree, origin):
    def capture(label):
        garden("input", "move 5 5")
        time.sleep(.25)
        _, x, y = canvas()
        path = out / (label + ".png")
        garden("shot", "-f", path)
        pixel = png(path)
        return bytes(c for j in range(y, y+512) for i in range(x, x+512) for c in pixel(i, j))

    garden("boot", "offscreen=1", MEMORY, "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
    other_opener(tree)
    garden("src", "import", tree)
    pin, code = garden("src", "hash", "main", "sketch.window.main").split()[:2]
    # Move main before this launcher has ever created a drawing. Matching
    # by code would choose the wrong revision even on the first launch.
    opener = tree / "sketch/window.g"
    opener.write_text("-- A newer default.\n" + opener.read_text())
    garden("src", "import", tree)
    newer, same = garden("src", "hash", "main", "sketch.window.main").split()[:2]
    assert newer != pin and same == code
    garden("halt")
    boot()
    wait("Your first drawing")
    assert '"Project Tools"' not in garden("tree")
    # Make Drawings the root, go to an ancestor through the title,
    # then walk both visits without opening a drawing.
    click("Drawings", first=True)  # Sidebar, above the gallery heading.
    wait('"0 items"')
    garden("input", "key 28 down", "key 28 up")
    time.sleep(.2)
    assert '"File Systems"' not in garden("tree")
    click("Drawings", first=True)
    click("Personal")
    wait(r'glyph-run at \d+,8 .*"Personal"')
    wait('"0 items"')  # Widen the root without changing the selection.
    caption_menu(garden)
    click("Back")
    wait('"0 items"')
    caption_menu(garden)
    click("Forward")
    wait(r'glyph-run at \d+,8 .*"Personal"')
    wait('"0 items"')
    caption_menu(garden)
    click("My Garden")
    wait('"Your first drawing"')
    # Leave a name field open under Home. Typing must go to the
    # foreground composer, even with two windows in the same cell.
    click("New Drawing...")
    wait('"Cancel"')
    tools()
    wait("Let's make something")
    garden("input", "key 16 down", "key 16 up")
    wait(r'glyph-run at [^\n]* visible [^\n]*"q"')
    garden("input", "key 14 down", "key 14 up")
    leave_home()
    click("Cancel")
    name("New Drawing", "Cypress Cove")
    wait_console(f"/garden/{HOME}#")  # The opener is Home's first unnamed child.
    wait('"Cypress Cove"')
    blank = capture("blank")
    assert blank == b"\xff" * len(blank)
    assert garden("src", "status", pin).startswith("on-demand ")
    assert garden("src", "status", newer).startswith("absent ")
    stroke((30, 250), (143, 127), (226, 195), (301, 149), (468, 245))
    cove = capture("first")
    assert cove != blank
    # Fullscreen keeps the same scene, drawing and rail width on return.
    live = canvas()
    garden("input", "key 125 down", "key 42 down", "key 33 down", "key 33 up", "key 42 up", "key 125 up")
    time.sleep(.4)
    wait(rf'cell/{live[0]}/node/\d+ box at \S+ \S+ visible \d+,\d+ 729x729 image')
    garden("input", "key 29 down", "key 1 down", "key 1 up", "key 29 up")
    time.sleep(.4)
    assert canvas() == live and capture("restored") == cove
    # Retain again even if the earlier on-demand pin was dropped elsewhere.
    garden("src", "drop", pin)
    assert garden("src", "status", pin).startswith("absent ")
    name("New Drawing", "Summer House")
    wait('"Summer House"')
    assert garden("src", "status", pin).startswith("on-demand ")
    assert canvas()[0] != live[0]
    assert capture("empty") == blank
    stroke((60, 215), (250, 90), (440, 215), (440, 420), (60, 420), (60, 215))
    summer = capture("summer")
    assert summer not in (blank, cove)
    house = canvas()
    assert canvases() == {live[0], house[0]} and live[0] != house[0]
    # Reveal the neighboring sheets, then activate Summer House in place.
    select_window(garden, "Cypress Cove")
    live = canvas()
    select_window(garden, "Summer House")
    house = canvas()
    assert canvases() == {live[0], house[0]}
    # Click the other sheet's radius control. Focus follows that
    # press, and each view keeps its own pen when switched by menu.
    tap(live[1]+13, live[2]+539)
    wait(rf'cell/{live[0]}/node/\d+ glyph-run [^\n]*"Radius 1"')
    assert canvases() == {live[0], house[0]}
    select_window(garden, "Summer House")
    wait(rf'cell/{house[0]}/node/\d+ glyph-run [^\n]*"Radius 3"')
    assert canvases() == {live[0], house[0]}
    # Selecting a file must leave both drawings attached.
    inspect("Cypress Cove")
    assert canvases() == {live[0], house[0]}
    wait('"Revision"')
    garden("shot", "-f", out / "inspect.png")
    separate_browser()
    assert canvases() == {live[0], house[0]}
    click("Open")
    assert capture("back") == cove and canvases() == {live[0], house[0]}
    select_window(garden, "My Garden")
    name("Make Alias", "Cove shortcut")
    wait('"Cove shortcut"')
    name("Rename", "Summer House")
    wait("That name is already taken")
    click("Cancel")
    name("Rename", "Cypress Bay")
    wait('"Cypress Bay"')
    live = canvas()
    assert canvases() == {live[0], house[0]}
    open_drawing("Cove shortcut")
    wait('"Alias of"')
    canvas()
    assert canvases() == {live[0], house[0]}
    stroke((100, 310), (306, 310))
    saved = capture("cove")
    assert saved != cove
    garden("src", "drop", pin)
    assert garden("src", "status", pin).startswith("absent ")
    select_window(garden, "My Garden")
    name("Duplicate", "Private Study")
    wait('"Private Study"')
    canvas()
    assert len(canvases()) == 3 and capture("copy") == saved
    assert garden("src", "status", pin).startswith("on-demand ")
    stroke((292, 55), (345, 89), (403, 48))
    private = capture("experiment")
    assert private != saved
    # Closing the target of an unfinished rename dismisses that field.
    inspect("Private Study")
    click("Rename...")
    wait('"Cancel"')
    select_window(garden, "Cypress Bay")
    close_drawing()
    wait('"Cancel"')
    select_window(garden, "Private Study")
    close_drawing()
    wait('"Closed"')
    assert '"Cancel"' not in garden("tree")
    open_drawing("Summer House")
    assert capture("reopened") == summer
    reopened = canvas()[0]
    select_window(garden, "My Garden")
    tools()
    leave_home()
    select_window(garden, "Summer House")
    assert canvas()[0] == reopened
    assert capture("returned") == summer
    client = tree / "sketch/client.g"
    client.write_text(client.read_text().replace("then 3 else drawing.THICK", "then 4 else drawing.THICK"))
    # A profile previously installed from the packaged Drawings launcher
    # explicitly keeps its original data grant. The shipped root shares
    # Home's grant with checkout. Leave sys.garden.main untouched.
    (tree / "legacy.g").write_text("""fn main ready wchan int = {
  use sys.desktop.root
  bedrock sys.platform.BEDROCK
  try sendraw ready (encode (prog sys.fs.main)) None
  root.run ready (binary sys.platform.SOURCE) root.Start { prog sys.home.drawings.session, root.Drawings } None
}
""")
    garden("src", "import", tree)
    moved, changed = garden("src", "hash", "main", "sketch.window.main").split()[:2]
    assert moved not in (pin, newer) and changed != code
    log = CONSOLE.read_text(errors="replace")
    assert ": fault:" not in log
    assert app_jobs(log) == 2  # Opener and view. The counter boot built the volume and clock.
    garden("halt")
    boot()
    wait('"My Garden"')
    assert garden("src", "status", pin).startswith("on-demand ")
    open_drawing("Cypress Bay")
    assert capture("restart") == saved
    wait('"Radius 3"')
    customize(pin, out)
    assert capture("after-trial") == saved
    assert "then 4 else" in garden("src", "show", "main", "sketch.client.radius")
    close_drawing()
    # The cached executable is still present. It must not substitute for
    # missing source or redirect the alias to the new main.
    garden("src", "drop", pin)
    select_window(garden, "My Garden")
    click("Desktop", first=True)
    open_drawing("Cove shortcut")
    wait("The saved program is unavailable")
    assert garden("src", "status", pin).startswith("absent ")
    name("New Drawing", "Autumn")
    canvas()
    assert garden("src", "status", pin).startswith("on-demand ")
    for label, sheet in [("Cypress Bay", saved), ("Summer House", summer),
                         ("Cove shortcut", saved), ("Private Study", private)]:
        open_drawing(label)
        assert capture("again-" + label) == sheet
        wait('"Radius 3"')
    # Send the last lift and Close in the same batch, without waiting
    # for Sketch to echo the mark or acknowledging a save in between.
    _, x, y = canvas()
    close_drawing(f"move {x+60} {y+420}", "down left", f"move {x+155} {y+420}", "up left")
    open_drawing("Private Study")
    after = capture("last-lift")
    k = 3 * (420 * 512 + 105)
    assert after[k:k+3] != private[k:k+3]
    log = CONSOLE.read_text(errors="replace")
    assert ": fault:" not in log
    assert app_jobs(log) == 2  # Only the private opener and view.
    # The installed launcher now has a different default opener. The
    # existing drawing still selects its saved program on the same volume.
    root = garden("src", "hash", "main", "legacy.main").split()[0]
    assert root in garden("stage", root)
    garden("activate", root)
    wait_console("current copied to good")
    wait_console(f"/garden/{HOME}.files,")
    open_drawing("Private Study")
    assert capture("installed") == after
    wait('"Radius 3"')
    stroke((124, 357), (360, 357))
    added = capture("added")
    assert added != after
    close_drawing()
    garden("halt")
    boot(fs=origin or "_build/apps/fs.g.bin")
    open_drawing("Private Study")
    assert capture("checkout") == added
    # The alias shares its target's program. Keeping that exact revision
    # should neither launch the target nor replace the current view.
    live = canvases()
    latest = garden("src", "status", moved).split()[0]
    select_window(garden, "My Garden")
    click("Desktop", first=True)
    inspect("Cove shortcut")
    wait('"On demand"')
    click("Keep Offline")
    if not origin:
        wait('"Install failed"')
        click("Retry")
        wait('"Install failed"')
        click("Cancel")
        assert '"Available offline"' not in garden("tree")
    else:
        wait('"Available offline"')
        assert garden("src", "status", pin).startswith("installed ")
    assert garden("src", "status", moved).split()[0] == latest
    assert canvases() == live
    caption_menu(garden)
    click("Devices")
    wait('"4 of 4 available offline"' if origin else '"0 of 4 available offline"')
    garden("shot", "-f", out / "devices.png")
    click("Offline Drawings")
    status = '"Available offline"' if origin else '"Install failed"'
    wait(status)
    assert garden("tree").count(status) == 4
    garden("src", "drop", pin)
    wait('"Program missing"')
    assert '"Available offline"' not in garden("tree")
    assert canvases() == live
    adopt(out, capture)
    defaults(out)
    review_existing(out, capture)
    print("Home checked one program for four drawings and observed its removal")
    print("Drawings crossed checkout to installed and back, including the last stroke")
    print("Home reopened both drawings, the alias and the independent copy after main moved")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--offline-origin", help="fixture fs.g.bin with both font ranges for Keep Offline")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp, tempfile.TemporaryDirectory() as profile:
        out = args.out or Path(tmp)
        out.mkdir(parents=True, exist_ok=True)
        # A profile disk outside the guest share keeps its build key across boots.
        os.environ["GARDEN_PROFILE"] = profile
        disk = Path(profile) / "disk.img"
        with disk.open("xb") as f:
            f.truncate(1 << 30)
        link = BUILD / (NAME + ".store.img")
        link.symlink_to(disk)
        try:
            run(out, Path(tmp) / "src", args.offline_origin)
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", NAME], cwd=ROOT, stdout=subprocess.DEVNULL, timeout=30)
            link.unlink(missing_ok=True)
