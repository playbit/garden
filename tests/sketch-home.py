#!/usr/bin/env python3
"""Open Sketch from Home across reboots and replace its code at the same label."""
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
NAME = "sheet" + uuid.uuid4().hex[:8]


def garden(op, *args, text=None):
    return subprocess.check_output([BUILD / "garden", op, "-n", NAME, *args],
                                   cwd=ROOT, input=text, text=True, timeout=120)


def locate(pattern):
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        tree = garden("tree")
        if m := re.search(pattern, tree):
            return tuple(map(float, m.groups()))
        time.sleep(.1)
    raise AssertionError((pattern, tree[-1500:]))


def click(label):
    x, y, w, h = locate(r'glyph-run at [^\n]*? visible ([\d.]+),([\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
                         + label + '"')
    garden("input", f"move {round(x+w/2)} {round(y+h/2)}", "down left", "up left")


def home():
    garden("boot", "offscreen=1", "network=0", "home=0", "gateway=1", "source=2", "gpu=3",
           "clipboard=4", "fs=5", "_build/apps/home.g.bin", "_build/apps/gateway.g.bin",
           "_build/apps/source.bin", "_build/apps/gpu.g.bin", "_build/apps/clipboard.g.bin",
           "_build/apps/fs.g.bin")
    click("sketch")
    click("Run")
    locate(r'cell/\d+/node/\d+ glyph-run at [^\n]*"Sketch"')
    time.sleep(.2)
    assert "sketch.main@main," in garden("cells")


def main(out):
    # Seed a fresh Source tree before the first Home listing.
    garden("boot", "offscreen=1", "network=0", "service=0", "gateway=0", "source=1",
           "_build/apps/gateway.g.bin", "_build/apps/source.bin")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        tree = Path(tmp) / "src"
        shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))
        garden("src", "import", tree)
    garden("halt")
    home()
    x, y, w, h = map(int, locate(r'box at \S+ \S+ visible (\d+),(\d+) (\d{3})x(\d{3}) image'))
    assert w == h

    def stroke(*points, lift=True):
        moves = [f"move {x + a} {y + b}" for a, b in points]
        garden("input", moves[0], "down left", *moves[1:], *(["up left"] if lift else []))
        time.sleep(.06)

    def capture(name):
        if name != "unfinished":
            garden("input", "move 5 5")
        time.sleep(.25)
        path = out / (name + ".png")
        garden("shot", "-f", path)
        pixel = png(path)
        return bytes(c for j in range(y, y+h) for i in range(x, x+w) for c in pixel(i, j))

    def color(sheet, a, b):
        k = 3 * (w * b + a)
        return sheet[k:k+3]

    blank = capture("blank")
    assert blank == b"\xff" * len(blank)
    stroke((38, 190), (122, 93), (180, 166), (218, 117), (305, 190))
    stroke((95, 124), (117, 133), (126, 121), (138, 133), (147, 125))
    stroke((167, h + 57))  # Leave the gold pen selected across shutdown.
    stroke((259, 53), (275, 59), (282, 76), (275, 92), (259, 99),
           (243, 92), (236, 76), (243, 59), (259, 53))
    first = capture("first")
    r, g, b = color(first, 259, 53)
    assert r > g > b
    # Close the presentation, then reopen it from the inspector. Only
    # the window disappeared. The same client still owns the gold pen.
    garden("input", "key 125 down", "key 17 down", "key 17 up", "key 125 up")
    time.sleep(.25)
    assert "sketch.main@main," in garden("cells")
    assert "512x512 image" not in garden("tree")
    click("Show Window")
    locate(r'cell/\d+/node/\d+ glyph-run at [^\n]*"Sketch"')
    time.sleep(.2)
    assert capture("reattached") == first
    garden("halt")
    home()
    assert capture("returned") == first
    stroke((42, 209), (300, 209))
    second = capture("continued")
    r, g, b = color(second, 104, 209)
    assert b > g > r  # A fresh blue pen.
    # Quit with a visible edit still under the pen.
    stroke((40, 60), (296, 250), lift=False)
    assert color(capture("unfinished"), 104, 107) == color(second, 104, 209)
    garden("halt")
    home()
    assert capture("recovered") == second
    print("Home reopened every committed pixel and dropped the unfinished drag")

    # Rebuild from the same ref with green as the new default ink.
    garden("src", "open", "main", "edit")
    garden("src", "put", "edit", "sketch.client", text="global ink int = 2\n")
    garden("src", "commit", "edit", "Start in green")
    garden("run", "sketch.main", "main", "client")
    assert capture("edited") == second
    stroke((80, 240), (128, 240))
    last = capture("green")
    r, g, b = color(last, 104, 240)
    assert g > b > r
    garden("halt")
    home()
    assert capture("again") == last
    print("Edited Sketch kept the drawing, used its new pen and reopened it")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        out = args.out or Path(tmp)
        out.mkdir(parents=True, exist_ok=True)
        try:
            main(out)
        finally:
            subprocess.run([BUILD / "garden", "halt", "-n", NAME], cwd=ROOT, stdout=subprocess.DEVNULL, timeout=30)
            (BUILD / (NAME + ".store.img")).unlink(missing_ok=True)
