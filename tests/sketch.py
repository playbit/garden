#!/usr/bin/env python3
"""After gmake, run python3 tests/sketch.py [--out DIR] on an Apple silicon Mac."""

import argparse
import hashlib
import math
import re
import shutil
import subprocess
import time
import uuid
from pathlib import Path

from edr import png

BUILD = Path(__file__).resolve().parents[1] / "_build"
NAME = "sketch" + uuid.uuid4().hex[:6]
LOG = BUILD / f"{NAME}.console"


def garden(command, *args):
    subprocess.run([BUILD / "garden", command, "-n", NAME, *args], cwd=BUILD.parent,
                   check=True, stdout=subprocess.DEVNULL, timeout=30)


def console():
    return LOG.read_text(errors="replace")


def frame():
    frames = re.findall(r"bedrock: frame (\d+):", console())
    return int(frames[-1]) if frames else 0


def settle(before):
    deadline = time.monotonic() + 15
    last, since = before, time.monotonic()
    while time.monotonic() < deadline:
        current = frame()
        if current != last:
            last, since = current, time.monotonic()
        if current > before and time.monotonic() - since > 0.25:
            return BUILD / "frames" / f"{current}.png"
        time.sleep(0.03)
    raise AssertionError(console()[-1600:])


def stroke(*points):
    # Keep each gesture short and leave time to drain between bursts.
    moves = [f"move {x} {y}" for x, y in points]
    garden("input", moves[0], "down left", *moves[1:], "up left")
    time.sleep(0.04)


def snapshot(label, before, out):
    garden("input", "move 5 5")
    path = settle(before)
    if out:
        shutil.copyfile(path, out / f"{label}.png")
    print(f"{label} in {path.name}")
    return png(path)


def sheet(pixel, left):
    return bytes(c for y in range(133, 645) for x in range(left, left + 512) for c in pixel(x, y))


def capture(label, before, out, pair=False):
    pixel = snapshot(label, before, out)
    paper = sheet(pixel, 64 if pair else 384)
    if pair:
        assert paper == sheet(pixel, 704), f"{label}: clients disagree"
    return paper


def landscape(label, out):
    before = frame()
    # Draw the ridgeline, snow and a setting sun.
    stroke((449, 435), (532, 295), (566, 334), (646, 229), (718, 337), (750, 302), (833, 435))
    stroke((502, 346), (526, 337), (541, 351), (561, 330))
    stroke((597, 294), (621, 286), (637, 304), (655, 286), (677, 304), (687, 291))
    stroke((730, 326), (751, 342), (766, 330))
    stroke((551, 702))
    stroke((858, 702))
    for radius in (36, 21, 7):
        stroke(*[(round(770 + radius * math.cos(i * math.pi / 5)), round(240 + radius * math.sin(i * math.pi / 5)))
                 for i in range(11)])
    stroke((815, 702))
    # Change ink and start the next line in one burst, before a new frame.
    garden("input", "move 465 702", "down left", "up left", "move 426 435",
           "down left", "move 855 435", "up left")
    for x, y, width in [(450, 461, 46), (772, 468, 60), (476, 499, 65), (730, 518, 53),
                        (554, 550, 23), (632, 566, 48), (510, 574, 33)]:
        stroke((x, y), (x + width, y))
    solo = capture(label, before, out)
    horizon = 3 * ((435 - 133) * 512 + 640 - 384)
    red, green, blue = solo[horizon:horizon + 3]
    assert blue > green > red, "first line after switching to blue used the previous ink"

    return solo


def standalone(out):
    binary = BUILD / "programs/sketch.g.bin"
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    garden("push", str(binary))
    before = frame()
    garden("start", digest, "left", "client")
    settle(before)
    left = landscape("private", out)

    before = frame()
    garden("start", digest, "right", "client")
    pair = snapshot("windows", before, out)
    blank = sheet(pair, 704)
    assert sheet(pair, 64) == left and blank == b"\xff" * len(left)
    before = frame()
    stroke((828, 702))  # green
    for x, y in [(840, 251), (1040, 319), (1108, 274)]:
        stroke((x, y), (x, 501))
        for dy in (50, 84, 118, 152):
            w = dy // 3
            stroke((x - w, y + dy), (x, y + dy - 38), (x + w, y + dy))
    stroke((770, 501), (1158, 501))
    pair = snapshot("independent", before, out)
    assert sheet(pair, 64) == left and sheet(pair, 704) != blank
    assert pair(960, 384) == (255, 255, 255)

    # Increase display scale. The smaller paper must map input back to
    # paper coordinates. Put a dot in the center and restore the scale.
    before = frame()
    garden("input", "key 125 down", "key 13 down", "key 13 up", "key 125 up")
    settle(before)
    before = frame()
    stroke((960, 384))
    resized = snapshot("resized", before, out)
    assert sheet(resized, 64) != left, "the scale did not change"
    before = frame()
    garden("input", "key 125 down", "key 12 down", "key 12 up", "key 125 up")
    pair = snapshot("restored", before, out)
    assert sheet(pair, 64) == left
    red, green, blue = pair(960, 384)
    assert green > blue > red, "the resized paper missed the green dot"

    before = frame()
    garden("start", digest, "right", "client")
    pair = snapshot("fresh", before, out)
    assert sheet(pair, 64) == left and sheet(pair, 704) == blank
    assert not re.search("fault:|FAILED|did not go|refused", console()), console()[-1800:]
    return left


def exercise(out, private):
    settle(1)
    solo = landscape("solo", out)
    assert solo == private, "same strokes produced different private and shared sheets"
    before = frame()
    stroke((824, 86))
    assert capture("joined", before, out, True) == solo
    before = frame()
    # Leo adds the near shore. Mira draws the boat from the left tile.
    for x, y in [(768, 340), (805, 370), (1125, 348)]:
        stroke((x, y), (x, 435))
        for dy in (18, 41, 63):
            w = dy // 3 + 7
            stroke((x - w, y + dy), (x, y + dy - 20), (x + w, y + dy))
    shore = capture("shore", before, out, True)
    assert shore != solo

    before = frame()
    stroke((274, 702))
    stroke((538, 702))
    stroke((262, 481), (377, 481), (360, 501), (278, 501), (263, 483), (370, 490))
    stroke((495, 702))
    stroke((318, 479), (318, 360), (260, 466), (318, 466))
    stroke((328, 383), (371, 466), (329, 466), (329, 385))
    stroke((102, 702))
    stroke((153, 243), (165, 245), (175, 255), (186, 245), (198, 243))
    stroke((202, 216), (213, 219), (219, 225), (226, 218), (235, 216))
    # Leo changes pen. A replacement keeps the mark and starts with
    # the original green pen, independent of Mira's tool selection.
    stroke((1000, 702))
    stroke((914, 529), (943, 529))
    together = capture("together", before, out, True)
    assert together != shore

    before = frame()
    stroke((1085, 86))
    assert capture("replaced", before, out, True) == together
    assert len(re.findall(r"compositor: client cell [0-9]+,", console())) == 3
    before = frame()
    stroke((989, 541), (1018, 541))
    together = capture("resumed", before, out, True)
    mark = 3 * ((541 - 133) * 512 + 1000 - 704)
    red, green, blue = together[mark:mark + 3]
    assert green > blue > red, "replacement did not start with its own green pen"
    before = frame()
    stroke((1177, 86))
    assert capture("alone", before, out) == together
    before = frame()
    stroke((600, 518), (622, 518))
    later = capture("later", before, out)
    assert later != together
    before = frame()
    stroke((824, 86))
    assert capture("rejoined", before, out, True) == later

    # Drag outside the left edge, move down, then return to the paper.
    before = frame()
    stroke((130, 280), (25, 280), (25, 570), (130, 570), (160, 570))
    returned = capture("reentry", before, out, True)
    edge = 3 * ((425 - 133) * 512)
    assert returned[edge:edge + 6] == later[edge:edge + 6], "motion outside painted the edge"
    inside = 3 * ((570 - 133) * 512 + 150 - 64)
    assert returned[inside:inside + 3] != later[inside:inside + 3], "pen did not resume on reentry"
    text = console()
    assert text.count("spawned by cell 0") == 5  # one service and four client lifetimes
    assert not re.search("fault:|FAILED|did not go|refused", text), text[-1800:]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    out = parser.parse_args().out
    if out:
        out.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(["./run.sh", "incognito=1", "_build/tests/sketch_stream.g.bin"],
                            cwd=BUILD.parent, stdout=subprocess.PIPE, text=True, check=True, timeout=45)
    assert "sketch: concurrent writers, stalled reader, replay and reconnect passed" in result.stdout, result.stdout
    assert "cell 0: exit 0" in result.stdout and "fault:" not in result.stdout, result.stdout
    print("Concurrent stream and page limit passed")
    garden("boot", "network=0", "offscreen=1", "incognito=1", "frames=4000", "service=0",
           "compositor=0", "gateway=1", "gpu=2", "_build/apps/compositor.g.bin",
           "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin")
    try:
        private = standalone(out)
    finally:
        garden("halt")
    garden("boot", "network=0", "offscreen=1", "incognito=1", "frames=4000", "service=0",
           "compositor=0", "gateway=1", "gpu=2", "prog0=/garden/_build/tests/sketch_demo/viewer.g.bin",
           "_build/tests/sketch_demo.g.bin", "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin")
    try:
        exercise(out, private)
    finally:
        garden("halt")


if __name__ == "__main__":
    main()
