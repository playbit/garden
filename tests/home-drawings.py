#!/usr/bin/env python3
"""Use real pointer and keyboard input to manage named drawings in Home."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import uuid

from edr import png

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
NAME = "draw" + uuid.uuid4().hex[:8]


def garden(op, *args):
    return subprocess.check_output([BUILD / "garden", op, "-n", NAME, *args],
                                   cwd=ROOT, text=True, timeout=120)


def boot():
    garden("boot", "offscreen=1", "network=0", "home=0", "gateway=1", "source=2", "gpu=3",
           "clipboard=4", "fs=5", "prog0=/garden/_build/programs/sys/home/drawings/volume.g.bin",
           "prog1=/garden/_build/programs/sketch/window.g.bin",
           "_build/programs/sys/home/drawings.g.bin", "_build/apps/gateway.g.bin",
           "_build/apps/source.bin", "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin",
           "_build/apps/fs.g.bin")


def wait(pattern):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        tree = garden("tree")
        if m := re.search(pattern, tree):
            return m
        time.sleep(.1)
    raise AssertionError((pattern, re.findall(r'"([^"]+)"', tree)[:40]))


def tap(x, y, *before):
    garden("input", *before, f"move {x} {y}", "down left", "up left")
    time.sleep(.15)


def click(label, *before):
    box = wait(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
               + re.escape(label) + '"')
    x, y, w, h = map(float, box.groups())
    tap(round(x+w/2), round(y+h/2), *before)


def name(action, text):
    click(action)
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


def canvas():
    return tuple(map(int, wait(r'cell/(\d+)/node/\d+ box at \S+ \S+ visible (\d+),(\d+) 512x512 image').groups()))


def stroke(*points):
    _, x, y = canvas()
    moves = [f"move {x+a} {y+b}" for a, b in points]
    garden("input", moves[0], "down left", *moves[1:], "up left")
    time.sleep(.1)


def run(out, tree):
    def capture(label):
        _, x, y = canvas()
        garden("input", "move 5 5")
        time.sleep(.25)
        path = out / (label + ".png")
        garden("shot", "-f", path)
        pixel = png(path)
        return bytes(c for j in range(y, y+512) for i in range(x, x+512) for c in pixel(i, j))

    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
    garden("src", "import", tree)
    pin = garden("src", "hash", "main", "sketch.window.main").split()[0]
    garden("halt")
    boot()
    wait("Choose New Drawing")
    name("New Drawing", "Cypress Cove")
    wait('"Cypress Cove"')
    blank = capture("blank")
    assert blank == b"\xff" * len(blank)
    assert garden("src", "status", pin).startswith("on-demand ")
    stroke((30, 250), (143, 127), (226, 195), (301, 149), (468, 245))
    cove = capture("first")
    assert cove != blank
    # In the 1280 x 800 guest the drawing starts at (500, 20).
    # The left square closes, the right rolls up without detaching.
    pixel = png(out / "first.png")
    assert [pixel(x, 25)[0] for x in (505, 523, 1243)] == [0, 255, 0]
    live = canvas()
    tap(1249, 31)
    garden("shot", "-f", out / "rolled.png")
    assert png(out / "rolled.png")(523, 25) == (204, 204, 204)
    assert "512x512 image" not in garden("tree")
    tap(880, 31)
    assert canvas() == live and capture("restored") == cove
    # Retain again even if the earlier on-demand pin was dropped elsewhere.
    garden("src", "drop", pin)
    assert garden("src", "status", pin).startswith("absent ")
    name("New Drawing", "Summer House")
    wait('"Summer House"')
    assert garden("src", "status", pin).startswith("on-demand ")
    assert capture("empty") == blank
    stroke((60, 215), (250, 90), (440, 215), (440, 420), (60, 420), (60, 215))
    summer = capture("summer")
    assert summer not in (blank, cove)
    click("Cypress Cove")
    assert capture("back") == cove
    name("Make Desktop Alias", "Cove shortcut")
    wait('"Cove shortcut"')
    name("Rename", "Summer House")
    wait("That name is already taken")
    click("Cancel")
    name("Rename", "Cypress Bay")
    wait('"Cypress Bay"')
    scene = canvas()[0]
    click("Cove shortcut")
    wait('"Alias of"')
    assert canvas()[0] == scene
    stroke((100, 310), (306, 310))
    saved = capture("cove")
    assert saved != cove
    garden("src", "drop", pin)
    assert garden("src", "status", pin).startswith("absent ")
    name("Duplicate", "Private Study")
    wait('"Private Study"')
    assert capture("copy") == saved
    assert garden("src", "status", pin).startswith("on-demand ")
    stroke((292, 55), (345, 89), (403, 48))
    private = capture("experiment")
    assert private != saved
    tap(511, 31)
    wait("Choose a drawing")
    click("Summer House")
    assert capture("reopened") == summer
    click("Home")
    click("Drawings")
    assert capture("returned") == summer
    client = tree / "sketch/client.g"
    client.write_text(client.read_text().replace('ui.title "Sketch"', 'ui.title "Sketch 2"'))
    garden("src", "import", tree)
    assert garden("src", "hash", "main", "sketch.window.main").split()[0] != pin
    assert ": fault:" not in (BUILD / (NAME + ".console")).read_text(errors="replace")
    garden("halt")
    boot()
    wait("Choose a drawing")
    # The packaged executable is still present. It must not substitute for
    # missing source or redirect the alias to the new main.
    garden("src", "drop", pin)
    click("Cove shortcut")
    wait("The saved program is unavailable")
    assert garden("src", "status", pin).startswith("absent ")
    name("New Drawing", "Autumn")
    canvas()
    assert garden("src", "status", pin).startswith("on-demand ")
    for label, sheet in [("Cypress Bay", saved), ("Summer House", summer),
                         ("Cove shortcut", saved), ("Private Study", private)]:
        click(label)
        assert capture("again-" + label) == sheet
        wait('"Sketch"')
    # Send the last lift and Close in the same batch, without waiting
    # for Sketch to echo the mark or acknowledging a save in between.
    _, x, y = canvas()
    tap(511, 31, f"move {x+60} {y+420}", "down left", f"move {x+155} {y+420}", "up left")
    wait("Choose a drawing")
    click("Private Study")
    after = capture("last-lift")
    k = 3 * (420 * 512 + 105)
    assert after[k:k+3] != private[k:k+3]
    assert ": fault:" not in (BUILD / (NAME + ".console")).read_text(errors="replace")
    print("Home reopened both drawings, the alias and the independent copy after main moved")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        out = args.out or Path(tmp)
        out.mkdir(parents=True, exist_ok=True)
        try:
            run(out, Path(tmp) / "src")
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", NAME], cwd=ROOT, stdout=subprocess.DEVNULL, timeout=30)
            (BUILD / (NAME + ".store.img")).unlink(missing_ok=True)
