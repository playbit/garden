#!/usr/bin/env python3
"""Hash sys.ui_gallery's frames at every display scale, in two boots.

From the repository root after gmake:
    python3 tests/ui-gallery.py [--out DIR]

Each boot is a disposable offscreen instance with the standalone
compositor and the gallery as its client. The display's scale is stepped
down from 1 to a half, then up a half at a time to four, with the
compositor's own keys, Command with - and =: eight scales, each once.
The last frame the display showed at each is the one that counts: its
SHA-256 as sv prints it. The frames of the two boots must hash the
same, scale for scale, and no two scales the same. With --out the first
boot's frame at each scale is copied there as a PNG, a pixel of the
display a pixel.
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


def boot(out):
    name = "uig" + uuid.uuid4().hex[:6]
    garden("boot", "-n", name, "offscreen=1", "incognito=1", "frames=400", "compositor=0", "gateway=1", "gpu=2",
           "_build/apps/compositor.g.bin", "_build/apps/gateway.bin", "_build/apps/gpu.bin")
    shown = []
    try:
        garden("load", "-n", name, "_build/programs/sys/ui_gallery.g.bin", "client")
        text = settle(name, "gallery: on screen")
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
        print(f"ui-gallery: scale {scale}: frame {a}, {mark} in the second boot")
    if [s for s, _ in first] != SCALES or [s for s, _ in second] != SCALES:
        sys.exit(f"ui-gallery: FAILED: the scales reached were {[s for s, _ in first]} and {[s for s, _ in second]}, not {SCALES}")
    if len({d for _, d in first}) != len(first):
        sys.exit("ui-gallery: FAILED: two scales drew the same frame")
    if not same:
        sys.exit("ui-gallery: FAILED: a frame's hash differs between two boots")
    print(f"ui-gallery: {len(first)} scales, every frame the same in two boots")


if __name__ == "__main__":
    main()
