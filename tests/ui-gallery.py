#!/usr/bin/env python3
"""Hash sys.ui_gallery's frames at every display scale and its pages at rest, in two boots.

From the repository root after gmake:
    python3 tests/ui-gallery.py [--out DIR]

Each boot is a disposable offscreen instance with the standalone
compositor and the gallery as its client. First the Motion page: a click
on its name opens it, a click on Move sends its boxes across by their
curves, and a second brings them back. The frame the Display rests at is
hashed each time, and the third must be the first: a motion ends at its
record's bits. Then the library's pages, each hashed at rest: Sizes;
Presence, where the drawer comes in and goes out again, after which the
frame must be the one before it came, and a chip leaves; List, as it
first comes, scrolled a hundred rows down, and back, which must be the
frame it first came as, the pointer on its first row in view each time,
since a frame has the cursor in it; and Kept, after the window was described again
twice, where each block must still say it was described once, and after
one block's version changed, where that one says twice. Then the first
page again, and the display's scale is
stepped down from 1 to a half, then up a half at a time to four, with
the compositor's own keys, Command with - and =: eight scales, each
once. The last frame the display showed at each is the one that counts:
its SHA-256 as sv prints it. The frames of the two boots must hash the
same, one for one, and no two scales the same. With --out the first
boot's frames are copied there as PNGs, a pixel of the display a pixel.
"""
import argparse
import re
import shutil
import subprocess
import sys
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
GARDEN = BUILD / "garden"
META, MINUS, EQUAL = 125, 12, 13
# From the scale a boot starts at, 1: down to a half, then up to four.
# The frame at each scale so reached counts, the boot's first at 1 not.
STEPS = [MINUS] + [EQUAL] * 7
SCALES = ["0.5", "1.0", "1.5", "2.0", "2.5", "3.0", "3.5", "4.0"]
FRAME = re.compile(r"sv: frame (\d+): (\d+)x(\d+) sha256 ([0-9a-f]+)")
SCALE = re.compile(r"compositor: the scale is ([0-9.]+): the display is (\d+)x(\d+)")


def garden(*args, check=True):
    done = subprocess.run([GARDEN, *args], cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if check and done.returncode != 0:
        sys.exit(f"ui-gallery: garden {' '.join(args)}: {done.stdout}{done.stderr}")
    return done


def console(name):
    path = BUILD / f"{name}.console"
    return path.read_bytes().decode("utf-8", "replace").replace("\r", "") if path.exists() else ""


def settle(name, want, seconds=20.0):
    """Wait until the console has `want` and no new frame for half a second."""
    deadline = time.monotonic() + seconds
    last, since = -1, time.monotonic()
    while time.monotonic() < deadline:
        text = console(name)
        frames = len(FRAME.findall(text))
        if frames != last:
            last, since = frames, time.monotonic()
        elif want in text and frames > 0 and time.monotonic() - since > 0.5:
            return text
        time.sleep(0.05)
    sys.exit(f"ui-gallery: the display did not come to rest with {want!r} on the console:\n{console(name)[-2000:]}")


def rest(name, before, seconds=20.0):
    """Wait until the Display has shown a frame past `before` and then none for half a second."""
    deadline = time.monotonic() + seconds
    last, since = -1, time.monotonic()
    while time.monotonic() < deadline:
        text = console(name)
        frames = len(FRAME.findall(text))
        if frames != last:
            last, since = frames, time.monotonic()
        elif frames > before and time.monotonic() - since > 0.5:
            return text
        time.sleep(0.05)
    sys.exit(f"ui-gallery: the display did not draw and come to rest:\n{console(name)[-2000:]}")


def point(name, label, click):
    """Move the pointer to the text `label`, where the inspector's tree says it is, and click it or not."""
    tree = garden("tree", "-n", name).stdout
    at = re.search(r"text at (-?[\d.]+),(-?[\d.]+) [^\n]*\"" + re.escape(label) + "\"$", tree, re.M)
    if at is None:
        sys.exit(f"ui-gallery: FAILED: no text {label!r} in the tree:\n{tree[-1500:]}")
    garden("input", "-n", name, f"move {round(float(at[1])) + 4} {round(float(at[2])) + 6}", *(["down left", "up left"] if click else []))


def wheel(name, label, dy):
    """Move the pointer onto the first text `label` that is whole in view, and turn the wheel by dy pixels, or not for 0."""
    tree = garden("tree", "-n", name).stdout
    at = re.search(r"text at \S+ visible (\d+),(\d+) \d+x1[0-9] [^\n]*\"" + re.escape(label) + "\"$", tree, re.M)
    if at is None:
        sys.exit(f"ui-gallery: FAILED: no text {label!r} in view in the tree:\n{tree[-1500:]}")
    garden("input", "-n", name, f"move {int(at[1]) + 4} {int(at[2]) + 6}", *([f"wheel 0 {dy}"] if dy else []))


# What each kept block and the window say of how often they were described, at the two frames of the Kept page.
COUNTS = {"kept": ["1", "1", "1", "2"], "kept changed": ["2", "1", "1", "2"]}


def counts(name):
    """The texts of the tree that are whole numbers, in its order."""
    tree = garden("tree", "-n", name).stdout
    return re.findall(r"text at [^\n]*\"(\d+)\"$", tree, re.M)


# The library's pages after Motion: what is done, and the name the frame it rests at is hashed under, None for none.
PAGES = [
    ("click", "Sizes", "sizes"),
    ("click", "Presence", None), ("point", "Open", "drawer in"), ("click", "Open", "drawer out"), ("click", "Close", "drawer back"),
    ("click", "Remove the first", "chips"),
    ("click", "List", None), ("wheel", 0, "list"), ("wheel", -2400, "list far"), ("wheel", 2400, "list back"),
    ("click", "Kept", None), ("click", "Describe the window", None), ("click", "Describe the window", "kept"), ("click", "Change", "kept changed"),
]


def boot(out):
    name = "uig" + uuid.uuid4().hex[:6]
    garden("boot", "-n", name, "offscreen=1", "incognito=1", "frames=1000", "compositor=0", "gateway=1", "gpu=2",
           "_build/apps/compositor.g.bin", "_build/apps/gateway.bin", "_build/apps/gpu.bin")
    shown = []
    try:
        garden("load", "-n", name, "_build/programs/sys/ui_gallery.g.bin", "client")
        text = settle(name, "gallery: on screen")
        # The pointer is on Move for all three frames, so that they differ by the motion alone.
        steps = [("click" if label else "point", label or "Move", said) for said, label in ((None, "Motion"), ("motion", None), ("moved", "Move"), ("back", "Move"))]
        for what, label, said in steps + PAGES + [("click", "Boxes", None)]:
            if what == "wheel":
                wheel(name, "A row of the list", label)
            else:
                point(name, label, what == "click")
            text = rest(name, len(FRAME.findall(text)))
            if said in COUNTS and counts(name) != COUNTS[said]:
                sys.exit(f"ui-gallery: FAILED: at {said} the kept blocks and the window say {counts(name)}, not {COUNTS[said]}")
            if said is not None:
                number, w, h, digest = FRAME.findall(text)[-1]
                shown.append((said, digest))
                if out is not None:
                    shutil.copy(BUILD / "frames" / f"{number}.png", out / f"gallery-{said.replace(' ', '-')}.png")
        for key in STEPS:
            garden("input", "-n", name, f"key {META} down", f"key {key} down", f"key {key} up", f"key {META} up")
            before = len(SCALE.findall(text))
            deadline = time.monotonic() + 10
            while len(SCALE.findall(console(name))) == before and time.monotonic() < deadline:
                time.sleep(0.05)
            text = settle(name, "compositor: the scale is")
            scale = SCALE.findall(text)[-1][0]
            number, w, h, digest = FRAME.findall(text)[-1]
            shown.append((scale, digest))
            if out is not None:
                shutil.copy(BUILD / "frames" / f"{number}.png", out / f"gallery-{scale}.png")
    finally:
        garden("halt", "-n", name, check=False)
        for leftover in BUILD.glob(f"{name}.*"):
            if leftover.is_file():
                leftover.unlink()
    return shown


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, help="copy the first boot's frame at each scale here")
    args = parser.parse_args()
    if args.out is not None:
        args.out.mkdir(parents=True, exist_ok=True)
    first = boot(args.out)
    second = boot(None)
    same = True
    for (scale, a), (_, b) in zip(first, second):
        mark = "the same" if a == b else f"DIFFERS: {b}"
        same = same and a == b
        print(f"ui-gallery: {scale if scale in SCALES else 'page'} {scale if scale not in SCALES else ''}".rstrip() + f": frame {a}, {mark} in the second boot")
    pages = [said for _, _, said in PAGES if said is not None]
    want = ["motion", "moved", "back"] + pages + SCALES
    if [s for s, _ in first] != want or [s for s, _ in second] != want:
        sys.exit(f"ui-gallery: FAILED: the frames taken were {[s for s, _ in first]} and {[s for s, _ in second]}, not {want}")
    frame = dict(first)
    if frame["motion"] != frame["back"] or frame["motion"] == frame["moved"]:
        sys.exit("ui-gallery: FAILED: the Motion page moved and moved back is not the page before it moved, or moved is the same")
    if frame["drawer in"] != frame["drawer back"] or frame["drawer in"] == frame["drawer out"]:
        sys.exit("ui-gallery: FAILED: the drawer that came and went left the page other than it was, or never showed")
    if frame["list"] != frame["list back"] or frame["list"] == frame["list far"]:
        sys.exit("ui-gallery: FAILED: the list scrolled away and back is not the list it was, or did not scroll")
    if frame["kept"] == frame["kept changed"]:
        sys.exit("ui-gallery: FAILED: a kept block's new version changed nothing")
    if len({d for _, d in first[len(want) - len(SCALES):]}) != len(SCALES):
        sys.exit("ui-gallery: FAILED: two scales drew the same frame")
    if not same:
        sys.exit("ui-gallery: FAILED: a frame's hash differs between two boots")
    print(f"ui-gallery: the Motion page at rest three times, {len(pages)} frames of the library's pages and {len(SCALES)} scales, every frame the same in two boots")


if __name__ == "__main__":
    main()
