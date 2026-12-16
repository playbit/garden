#!/usr/bin/env python3
"""Share just sketch.main between two stores. Open the pin offline through Home."""
import argparse
import importlib
from pathlib import Path
import re
import shutil
import tempfile
import time
import uuid

desktop = importlib.import_module("test-desktop")
garden, src, build = desktop.garden, desktop.src, desktop.build


def label(instance, text):
    pattern = (r'glyph-run at [^\n]*? visible (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) color \w+ "'
               + re.escape(text) + '"')
    end = time.monotonic() + 120
    while time.monotonic() < end:
        tree = garden("tree", instance, check=False)
        if tree.returncode == 0 and (match := re.search(pattern, tree.stdout)):
            x, y, w, h = map(float, match.groups())
            return f"move {round(x + w / 2)} {round(y + h / 2)}"
        time.sleep(.1)
    raise RuntimeError(f"Home did not show {text}: {tree.stderr}\n{tree.stdout[-1500:]}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    out = parser.parse_args().out
    if out:
        out.mkdir(parents=True, exist_ok=True)
    tag = uuid.uuid4().hex[:6]
    a, b = "ink" + tag, "pen" + tag
    live = set()

    def stop():
        for n in list(live):
            garden("halt", n)
            live.remove(n)

    try:
        for n in a, b:
            live.add(n)
            garden("boot", n, "offscreen=1", "network=0", "service=0", "gateway=0", "source=1", "fs=2",
                   "peer=1", "_build/apps/gateway.g.bin", "_build/apps/source.bin", "_build/installed-blobs/fs.g.bin")
        with tempfile.TemporaryDirectory(dir=build) as tmp:
            tree = Path(tmp) / "src"
            shutil.copytree(build.parent / "src", tree, ignore=shutil.ignore_patterns("tests", "c", ".base"))
            src(a, "import", str(tree))
        root = src(a, "hash", "main", "sketch.main").split()[0]
        print(root, flush=True)
        src(a, "publish", root)
        with desktop.pong.link(a, b):
            assert src(b, "add", root) == "fetching"
            desktop.progress(b, root, "installed")
        stop()

        # No peer, network or test font origin. Home has never imported Sketch.
        live.add(b)
        garden("boot", b, "offscreen=1", "network=0", "home=0", "gateway=1", "source=2",
               "gpu=3", "fs=4", "clipboard=5", "_build/apps/home.g.bin", "_build/apps/gateway.g.bin",
               "_build/apps/source.bin", "_build/apps/gpu.g.bin", "_build/apps/fs.g.bin", "_build/apps/clipboard.g.bin")
        assert src(b, "collect") == "0 cached objects collected"
        # Home moves the hash buttons when the first listing finds no main.
        label(b, "The source graph is empty: nothing was imported into it.")
        garden("input", b, label(b, "Add by hash..."), "down left", "up left")
        target = label(b, "sketch.main")
        if out:
            garden("shot", b, "-f", str(out / "installed.png"))
        garden("input", b, target, "down left", "up left")
        label(b, "Sketch")
        cells = garden("cells", b).stdout
        assert re.search(rf"source-{root}, [^\n]*a client of the compositor", cells), cells
        print(f"Home opened source-{root} offline")
        if out:
            garden("shot", b, "-f", str(out / "offline.png"))
    finally:
        stop()
        for n in a, b:
            (build / (n + ".store.img")).unlink(missing_ok=True)


if __name__ == "__main__":
    main()
