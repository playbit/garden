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

    right = sheet(pair, 704)
    before = frame()
    garden("start", digest, "right", "client")
    pair = snapshot("reopened", before, out)
    assert sheet(pair, 64) == left and sheet(pair, 704) == right
    assert not re.search(": fault:|FAILED|did not go|refused", console()), console()[-1800:]
    return left


def button(x, label, out, expected, pair=False):
    before = frame()
    stroke((x, 86))
    assert capture(label, before, out, pair) == expected, f"{label}: the drawing changed"


def mira_x():
    # While the old scene drains, the compositor can assign the new
    # view a different tile. Find Mira by her blue background.
    pixel = png(BUILD / "frames" / f"{frame()}.png")
    left, right = pixel(32, 80), pixel(672, 80)
    assert (left[2] > left[0]) != (right[2] > right[0])
    return 0 if left[2] > left[0] else 640


def exercise(out, private):
    settle(1)
    solo = landscape("solo", out)
    assert solo == private, "same strokes produced different private and shared sheets"
    button(824, "joined", out, solo, True)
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

    button(1085, "replaced", out, together, True)
    assert len(re.findall(r"compositor: client cell [0-9]+,", console())) == 3
    before = frame()
    leo = 640 - mira_x()
    stroke((leo + 349, 541), (leo + 378, 541))
    together = capture("resumed", before, out, True)
    mark = 3 * ((541 - 133) * 512 + 1000 - 704)
    red, green, blue = together[mark:mark + 3]
    assert green > blue > red, "replacement did not start with its own green pen"
    button(leo + 537, "alone", out, together)
    before = frame()
    stroke((600, 518), (622, 518))
    later = capture("later", before, out)
    assert later != together
    button(824, "rejoined", out, later, True)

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
    assert not re.search(": fault:|FAILED|did not go|refused", text), text[-1800:]


def replay_counts():
    scenes = re.findall(r"sketch: scene (\d+) replayed (\d+) strokes", console())
    assert len(set(scene for scene, _ in scenes)) == len(scenes), "reused a scene"
    return [int(n) for _, n in scenes]


def clients():
    # An immediate replacement can reuse the same cell number.
    text = subprocess.check_output([BUILD / "garden", "cells", "-n", NAME],
                                   cwd=BUILD.parent, timeout=15, text=True)
    return set(re.findall(r"cell (\d+): [^\n]+sketch_\w+\.g\.bin#\d+,[^\n]*incarnation (\d+)", text))


def outage(out):
    settle(1)
    initial = clients()
    assert len(initial) == 2
    before = frame()
    stroke((594, 702))  # red
    stroke((470, 230), (540, 265))
    paper = capture("first", before, out)
    pos = 3 * ((230 - 133) * 512 + 470 - 384)
    red, green, blue = paper[pos:pos + 3]
    assert red > green > blue
    button(824, "both", out, paper, True)
    both = clients()
    assert initial < both and len(both) == 3
    assert replay_counts() == [0, 2]

    # Mira leaves a red pen behind. Leo continues with the same service
    # while the first tile has no scene or subscription.
    button(360, "mira-away", out, paper)
    survivors = clients()
    assert len(survivors) == 2 and survivors < both
    assert len(initial & survivors) == 1
    before = frame()
    stroke((526, 352), (648, 270), (784, 355))
    more = capture("gap", before, out)
    assert more != paper
    button(824, "mira-back", out, more, True)
    assert replay_counts() == [0, 2, 5]
    current = clients()
    assert survivors < current and len(current) == 3 and current != both

    # Every replacement must acquire a new scene even when the same
    # application revision comes straight back.
    for i in range(2):
        button(mira_x() + 445, f"replace-{i}", out, more, True)
        assert replay_counts() == [0, 2, 5] + [5] * (i + 1)
        new = clients()
        assert new & current == survivors and len(new) == 3
        current = new
    before = frame()
    mira = mira_x()
    stroke((mira + 248, 454), (mira + 345, 454))
    resumed = capture("new-pen", before, out, True)
    pos = 3 * ((454 - 133) * 512 + 300 - 64)
    red, green, blue = resumed[pos:pos + 3]
    assert blue > green > red, "Mira kept the old pen"

    # Take Leo away, cancel his pending return and then signal that a
    # scene is available. Only a new, explicit join may start a client.
    button(640 - mira + 360, "leo-away", out, resumed)
    remaining = clients()
    assert len(remaining) == 2 and remaining < current
    assert remaining & survivors == initial & survivors
    button(695, "closed", out, resumed)
    button(823, "still-closed", out, resumed)
    before = frame()
    stroke((637, 510), (715, 510))
    later = capture("after-close", before, out)
    assert later != resumed and clients() == remaining
    assert replay_counts() == [0, 2, 5, 5, 5]
    button(824, "manual-join", out, later, True)
    assert replay_counts() == [0, 2, 5, 5, 5, 9]
    assert remaining < clients()

    # Both tiles can request departure before either receives a status
    # update. Leave one live controller whichever request wins.
    before = frame()
    garden("input", "move 360 86", "down left", "up left",
           "move 1000 86", "down left", "up left")
    assert capture("simultaneous", before, out) == later
    assert len(clients()) == 2
    button(824, "recovered", out, later, True)
    assert replay_counts() == [0, 2, 5, 5, 5, 9, 9]


def refused(out):
    settle(1)
    initial = clients()
    before = frame()
    stroke((824, 86))
    blank = capture("joined-before-failure", before, out, True)
    before = frame()
    stroke((808, 402), (968, 275))
    marked = capture("before-failure", before, out, True)
    assert marked != blank
    button(1085, "failed", out, marked)
    assert console().count("sketch: unavailable view revision") == 1
    assert replay_counts() == [0, 0] and clients() == initial
    before = frame()
    stroke((648, 275), (814, 402))
    later = capture("after-failure", before, out)
    assert later != marked and clients() == initial
    button(824, "retry", out, later, True)
    assert replay_counts() == [0, 0, 4] and initial < clients()


def demo(program, test, *args, base="_build"):
    garden("boot", "network=0", "offscreen=1", "incognito=1", "frames=4000", "service=0",
           "compositor=0", "gateway=1", "gpu=2", f"prog0=/garden/{base}/tests/sketch_demo/viewer.g.bin",
           f"{base}/tests/{program}.g.bin", f"{base}/apps/gateway.g.bin", f"{base}/apps/gpu.g.bin")
    try:
        test(*args)
        assert not re.search(": fault:|FAILED|did not go", console()), console()[-1800:]
    finally:
        garden("halt")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    out = parser.parse_args().out
    if out:
        out.mkdir(parents=True, exist_ok=True)
    result = subprocess.run(["./run.sh", "incognito=1", "_build/tests/sketch_stream.g.bin"],
                            cwd=BUILD.parent, stdout=subprocess.PIPE, text=True, check=True, timeout=45)
    assert "sketch: concurrent writers, stalled reader, replay and reconnect passed" in result.stdout, result.stdout
    assert "cell 0: exit 0" in result.stdout and ": fault:" not in result.stdout, result.stdout
    print("Concurrent stream and page limit passed")
    garden("boot", "network=0", "offscreen=1", "incognito=1", "frames=4000", "service=0",
           "compositor=0", "gateway=1", "gpu=2", "_build/apps/compositor.g.bin",
           "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin")
    try:
        private = standalone(out)
    finally:
        garden("halt")
    demo("sketch_demo", exercise, out, private)
    demo("sketch_demo", outage, out)
    demo("sketch_refusal", refused, out)


if __name__ == "__main__":
    main()
