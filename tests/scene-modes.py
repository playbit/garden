#!/usr/bin/env python3
"""One scene run three ways gives the same frame (docs/scene.md 3.1).

From the repository root after gmake:
    python3 tests/scene-modes.py

Three boots without a window, each of tests.scene_modes' one scene at
1280 x 800, a pixel a unit:
  central    the compositor in its own cell, the scene's program its
             client: Bedrock prints the SHA-256 of every frame the memory
             Display shows
  worker     the program spawns std.scene.worker.serve as a cell of its
             own, gives it the GPU and is its client; the worker's frame
             arrives in a Memory object, which the program hashes
  in_program  the program puts the records into std.scene.store and draws
             with std.paint itself, and hashes what it read back
All three convert the linear picture with std.paint.sdr, and the worker
and the program hash their bytes as Bedrock hashes a Display's (bedrock/display.c,
dump). The worker's and the program's frame must be the same, and the
compositor's Display must have shown it.
"""
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TESTS = "_build/tests/scene_modes"
FRAME = re.compile(r"bedrock: frame (\d+): (\d+)x(\d+) sha256 ([0-9a-f]+)")
OWN = re.compile(r"scene_modes: (\w+): frame sha256 ([0-9a-f]{64})")
MODES = {
    "central": ["compositor=0", "gpu=2", "frames=8", "_build/apps/compositor.g.bin", f"{TESTS}/central.g.bin", "_build/apps/gpu.g.bin"],
    "worker": ["gpu=0", "_build/apps/gpu.g.bin", f"{TESTS}/worker.g.bin"],
    "in_program": ["gpu=0", "_build/apps/gpu.g.bin", f"{TESTS}/in_program.g.bin"],
}


def boot(mode, words):
    done = subprocess.run(["./run.sh", "incognito=1", *words], cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, timeout=180)
    text = (done.stdout + done.stderr).decode("utf-8", "replace").replace("\r", "")
    if ": fault:" in text or "FAILED" in text or "scene_modes: shown" not in text:
        sys.exit(f"scene-modes: FAILED: {mode} did not show its scene:\n{text[-3000:]}")
    return text


def main():
    texts = {mode: boot(mode, words) for mode, words in MODES.items()}
    display = [digest for _, _, _, digest in FRAME.findall(texts["central"])]
    own = {}
    for mode in ("worker", "in_program"):
        found = [digest for who, digest in OWN.findall(texts[mode]) if who == mode]
        if len(found) != 1:
            sys.exit(f"scene-modes: FAILED: {mode} printed {len(found)} frames, not one")
        own[mode] = found[0]
        print(f"scene-modes: {mode}: frame {found[0]}")
    print(f"scene-modes: central: the Display showed {', '.join(d[:16] for d in display)}")
    if own["worker"] != own["in_program"]:
        sys.exit("scene-modes: FAILED: the worker's frame is not the program's")
    if own["worker"][:16] not in display:
        sys.exit("scene-modes: FAILED: the compositor's Display never showed the frame the worker and the program drew")
    if len(set(display)) < 2:
        sys.exit("scene-modes: FAILED: the Display showed one frame only, so the scene's is not told from the empty Display's")
    print("scene-modes: one frame centrally, in a worker cell and in the program")


if __name__ == "__main__":
    main()
