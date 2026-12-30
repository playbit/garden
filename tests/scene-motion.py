#!/usr/bin/env python3
"""A motion costs its client no turn, and the Display rests when it does.

From the repository root after gmake full:
    python3 tests/scene-motion.py

Boots a disposable offscreen instance with the standalone compositor and
tests.motion_rest as its client, which starts a spring of half a second
and then only waits. Bedrock prints a line for every frame the Display shows.
The frames must stop, which is the motion at rest, and none may follow in
the second after: a scene at rest draws nothing. Then the pointer is
moved over the client, which says how many frames it heard of since it
put the motion: one, the answer to its present. The compositor drew the
rest by itself and told nobody.
"""
import re
import subprocess
import sys
import time
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
GARDEN = BUILD / "garden"
FRAME = re.compile(r"bedrock: frame (\d+): (\d+)x(\d+) sha256 ([0-9a-f]+)")
HEARD = re.compile(r"motion_rest: the pointer came: (\d+) frames heard")


def garden(*args, check=True):
    done = subprocess.run([GARDEN, *args], cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if check and done.returncode != 0:
        sys.exit(f"scene-motion: garden {' '.join(args)}: {done.stdout}{done.stderr}")
    return done


def console(name):
    path = BUILD / f"{name}.console"
    return path.read_bytes().decode("utf-8", "replace").replace("\r", "") if path.exists() else ""


def rest(name, want, seconds=30.0):
    """Wait until the console has `want` and no new frame for half a second."""
    deadline = time.monotonic() + seconds
    last, since = -1, time.monotonic()
    while time.monotonic() < deadline:
        text = console(name)
        frames = len(FRAME.findall(text))
        if frames != last:
            last, since = frames, time.monotonic()
        elif want in text and time.monotonic() - since > 0.5:
            return text
        time.sleep(0.02)
    sys.exit(f"scene-motion: FAILED: the Display did not come to rest after {want!r}:\n{console(name)[-2000:]}")


def main():
    name = "smo" + uuid.uuid4().hex[:6]
    garden("boot", "-n", name, "offscreen=1", "incognito=1", "frames=400", "compositor=0", "gateway=1", "gpu=2",
           "_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin")
    try:
        garden("load", "-n", name, "_build/tests/motion_rest.g.bin", "client")
        text = rest(name, "motion_rest: moving")
        at = text.index("motion_rest: moving")
        before = len(FRAME.findall(text[:at]))
        drawn = FRAME.findall(text)
        time.sleep(1.0)
        after = FRAME.findall(console(name))
        if len(after) != len(drawn):
            sys.exit(f"scene-motion: FAILED: {len(after) - len(drawn)} frames were drawn in the second after the motion came to rest")
        moved = len(drawn) - before
        if moved < 10 or len({d for *_, d in drawn[before:]}) < 10:
            sys.exit(f"scene-motion: FAILED: {moved} frames after the motion was put, which is no motion")
        if drawn[-1][3] == drawn[-2][3]:
            sys.exit("scene-motion: FAILED: the last two frames are the same picture: one was drawn after the rest")
        garden("input", "-n", name, "move 300 200")
        deadline = time.monotonic() + 10
        heard = None
        while heard is None and time.monotonic() < deadline:
            heard = HEARD.search(console(name))
            time.sleep(0.05)
        if heard is None:
            sys.exit(f"scene-motion: FAILED: the client did not say what it heard:\n{console(name)[-1500:]}")
        print(f"scene-motion: {moved} frames after the motion was put, none in the second after its rest")
        print(f"scene-motion: the client heard of {heard.group(1)} of them")
        if heard.group(1) != "1":
            sys.exit("scene-motion: FAILED: the client heard of more than the frame that answered its present")
        print("scene-motion: the compositor drew the motion by itself and rested")
    finally:
        garden("halt", "-n", name, check=False)
        for leftover in BUILD.glob(f"{name}.*"):
            if leftover.is_file():
                leftover.unlink()


if __name__ == "__main__":
    main()
