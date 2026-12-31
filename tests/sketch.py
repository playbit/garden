#!/usr/bin/env python3
"""After gmake full, run python3 tests/sketch.py [--out DIR] on an Apple silicon Mac."""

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
    return subprocess.run([BUILD / "garden", command, "-n", NAME, *args], cwd=BUILD.parent,
                          check=True, stdout=subprocess.PIPE, timeout=30, text=True).stdout


def console():
    return LOG.read_text(errors="replace")


def frame():
    return int(re.findall(r"bedrock: frame (\d+):", console())[-1])


def wait(probe, what):
    deadline = time.monotonic() + 60
    while not (value := probe()):
        assert time.monotonic() < deadline, f"timed out waiting for {what}: {console()[-1600:]}"
        time.sleep(0.01)
    return value


def onscreen():
    # The tree names the frame on the display and the pointer drawn in it,
    # in units of the display's scale. Before the first frame it is all zero.
    n, width, x = re.match(r"frame (\d+): (\d+)x[^;]*; pointer ([\d.]+),", garden("tree")).groups()
    return n, round(float(x) * 1280 / max(int(width), 1))


def park():
    # Move the pointer beside the paper, to a place the display does not show
    # it at. The compositor takes input in order: the frame that has it there
    # comes after all input from before. vzrun copies the console to its file
    # on a thread of its own, so wait for that frame's line too: the file then
    # holds what was printed before it.
    x = 9 if onscreen()[1] == 5 else 5
    garden("input", f"move {x} 5")

    def shown():
        n, at = onscreen()
        return at == x and f"bedrock: frame {n}:" in console() and n

    return wait(shown, "the parked pointer")


def programs():
    # A cell's exits grow with every turn it takes. The compositor, Gateway
    # and GPU, which are cells 0 to 2, take turns to answer the test.
    cells = re.findall(r"cell (\d+): [^\n]*, (\w+), (\d+) exits[^\n]*, incarnation (\d+)", garden("cells"))
    return [cell for cell in cells if int(cell[0]) > 2]


def idle():
    cells = programs()
    return all(state == "waiting" for _, state, _, _ in cells) and cells


def settle():
    """Return the picture once everything sent so far is drawn.

    A display without new frames can be slow instead of finished. So park
    the pointer twice, which has the compositor draw what its clients had
    sent. The drawing is finished when that gives no program a turn, and
    leaves the picture as it was, which a motion the compositor draws by
    itself would change.
    """
    last = None

    def finished():
        nonlocal last
        park()
        path = BUILD / "frames" / f"{park()}.png"
        now = idle(), path.read_bytes()
        same, last = now[0] and now == last, now
        return same and path

    return wait(finished, "the drawing to finish")


def gesture(*events):
    # The compositor drops what a view has no room for in its queue of 16
    # messages. Wait until the programs have taken this gesture, and keep
    # each one short enough to fit.
    garden("input", *events)
    park()
    wait(idle, "the programs to take a gesture")


def stroke(*points):
    moves = [f"move {x} {y}" for x, y in points]
    gesture(moves[0], "down left", *moves[1:], "up left")


def snapshot(label, out):
    path = settle()
    if out:
        shutil.copyfile(path, out / f"{label}.png")
    print(f"{label} in {path.name}")
    return png(path)


def sheet(pixel, left):
    return bytes(c for y in range(133, 645) for x in range(left, left + 512) for c in pixel(x, y))


def capture(label, out, pair=False):
    pixel = snapshot(label, out)
    paper = sheet(pixel, 64 if pair else 384)
    if pair:
        assert paper == sheet(pixel, 704), f"{label}: clients disagree"
    return paper


def landscape(label, out):
    # Draw the ridgeline, snow and a setting sun.
    stroke((449, 435), (532, 295), (566, 334), (646, 229), (718, 337), (750, 302), (833, 435))
    stroke((502, 346), (526, 337), (541, 351), (561, 330))
    stroke((597, 294), (621, 286), (637, 304), (655, 286), (677, 304), (687, 291))
    stroke((730, 326), (751, 342), (766, 330))
    stroke((551, 702))
    stroke((858, 702))
    for radius in (36, 21, 7):
        stroke(*[(round(770 + radius * math.cos(i * math.pi / 4)), round(240 + radius * math.sin(i * math.pi / 4)))
                 for i in range(9)])
    stroke((815, 702))
    # Change ink and start the next line in one burst, before a new frame.
    gesture("move 465 702", "down left", "up left", "move 426 435",
            "down left", "move 855 435", "up left")
    for x, y, width in [(450, 461, 46), (772, 468, 60), (476, 499, 65), (730, 518, 53),
                        (554, 550, 23), (632, 566, 48), (510, 574, 33)]:
        stroke((x, y), (x + width, y))
    solo = capture(label, out)
    horizon = 3 * ((435 - 133) * 512 + 640 - 384)
    red, green, blue = solo[horizon:horizon + 3]
    assert blue > green > red, "first line after switching to blue used the previous ink"

    return solo


def standalone(out):
    binary = BUILD / "programs/sketch.g.bin"
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    garden("push", str(binary))
    garden("start", digest, "left", "client")
    settle()
    left = landscape("private", out)

    garden("start", digest, "right", "client")
    pair = snapshot("windows", out)
    blank = sheet(pair, 704)
    assert sheet(pair, 64) == left and blank == b"\xff" * len(left)
    stroke((828, 702))  # green
    for x, y in [(840, 251), (1040, 319), (1108, 274)]:
        stroke((x, y), (x, 501))
        for dy in (50, 84, 118, 152):
            w = dy // 3
            stroke((x - w, y + dy), (x, y + dy - 38), (x + w, y + dy))
    stroke((770, 501), (1158, 501))
    pair = snapshot("independent", out)
    assert sheet(pair, 64) == left and sheet(pair, 704) != blank
    assert pair(960, 384) == (255, 255, 255)

    # Increase display scale. The smaller paper must map input back to
    # paper coordinates. Put a dot in the center and restore the scale.
    garden("input", "key 125 down", "key 13 down", "key 13 up", "key 125 up")
    settle()
    stroke((960, 384))
    resized = snapshot("resized", out)
    assert sheet(resized, 64) != left, "the scale did not change"
    garden("input", "key 125 down", "key 12 down", "key 12 up", "key 125 up")
    pair = snapshot("restored", out)
    assert sheet(pair, 64) == left
    red, green, blue = pair(960, 384)
    assert green > blue > red, "the resized paper missed the green dot"

    right = sheet(pair, 704)
    garden("start", digest, "right", "client")
    pair = snapshot("reopened", out)
    assert sheet(pair, 64) == left and sheet(pair, 704) == right
    assert not re.search(": fault:|FAILED|did not go|refused", console()), console()[-1800:]
    return left


def button(x, label, out, expected, pair=False):
    stroke((x, 86))
    assert capture(label, out, pair) == expected, f"{label}: the drawing changed"


def mira_x():
    # While the old scene drains, the compositor can assign the new
    # view a different tile. Find Mira by her blue background.
    pixel = png(BUILD / "frames" / f"{frame()}.png")
    left, right = pixel(32, 80), pixel(672, 80)
    assert (left[2] > left[0]) != (right[2] > right[0])
    return 0 if left[2] > left[0] else 640


def exercise(out, private):
    opened()
    solo = landscape("solo", out)
    assert solo == private, "same strokes produced different private and shared sheets"
    button(824, "joined", out, solo, True)
    # Leo adds the near shore. Mira draws the boat from the left tile.
    for x, y in [(768, 340), (805, 370), (1125, 348)]:
        stroke((x, y), (x, 435))
        for dy in (18, 41, 63):
            w = dy // 3 + 7
            stroke((x - w, y + dy), (x, y + dy - 20), (x + w, y + dy))
    shore = capture("shore", out, True)
    assert shore != solo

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
    together = capture("together", out, True)
    assert together != shore

    button(1085, "replaced", out, together, True)
    assert len(re.findall(r"compositor: client cell [0-9]+,", console())) == 3
    leo = 640 - mira_x()
    stroke((leo + 349, 541), (leo + 378, 541))
    together = capture("resumed", out, True)
    mark = 3 * ((541 - 133) * 512 + 1000 - 704)
    red, green, blue = together[mark:mark + 3]
    assert green > blue > red, "replacement did not start with its own green pen"
    button(leo + 537, "alone", out, together)
    stroke((600, 518), (622, 518))
    later = capture("later", out)
    assert later != together
    button(824, "rejoined", out, later, True)

    # Drag outside the left edge, move down, then return to the paper.
    stroke((130, 280), (25, 280), (25, 570), (130, 570), (160, 570))
    returned = capture("reentry", out, True)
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


def opened():
    # The first view starts after garden boot returns.
    wait(replay_counts, "the first view")
    settle()


def clients():
    # An immediate replacement can reuse the same cell number.
    return set(re.findall(r"cell (\d+): [^\n]+sketch_\w+\.g\.bin#\d+,[^\n]*incarnation (\d+)", garden("cells")))


def outage(out):
    opened()
    initial = clients()
    assert len(initial) == 2
    stroke((594, 702))  # red
    stroke((470, 230), (540, 265))
    paper = capture("first", out)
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
    stroke((526, 352), (648, 270), (784, 355))
    more = capture("gap", out)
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
    mira = mira_x()
    stroke((mira + 248, 454), (mira + 345, 454))
    resumed = capture("new-pen", out, True)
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
    stroke((637, 510), (715, 510))
    later = capture("after-close", out)
    assert later != resumed and clients() == remaining
    assert replay_counts() == [0, 2, 5, 5, 5]
    button(824, "manual-join", out, later, True)
    assert replay_counts() == [0, 2, 5, 5, 5, 9]
    assert remaining < clients()

    # Both tiles can request departure before either receives a status
    # update. Leave one live controller whichever request wins.
    garden("input", "move 360 86", "down left", "up left",
           "move 1000 86", "down left", "up left")
    assert capture("simultaneous", out) == later
    assert len(clients()) == 2
    button(824, "recovered", out, later, True)
    assert replay_counts() == [0, 2, 5, 5, 5, 9, 9]


def refused(out):
    opened()
    initial = clients()
    stroke((824, 86))
    blank = capture("joined-before-failure", out, True)
    stroke((808, 402), (968, 275))
    marked = capture("before-failure", out, True)
    assert marked != blank
    button(1085, "failed", out, marked)
    assert console().count("sketch: unavailable view revision") == 1
    assert replay_counts() == [0, 0] and clients() == initial
    stroke((648, 275), (814, 402))
    later = capture("after-failure", out)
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
