"""Run prebuilt Home, Gateway, GPU and Sketch on a disposable store."""
from hashlib import sha256
from pathlib import Path
import re
import runpy
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "_build"
sys.path.append(str(ROOT / "tests"))
from desktop.recovery import wait
from edr import png
import sketch
import reopen

HOME = "src.sys.home.main"
SKETCH = "src.sketch.main"
GPU = "src.sys.gpu.main"
GATEWAY = "src.sys.gateway.main"
GALLERY = "src.sys.ui_gallery.main"
DEMO = "src.tests.sketch_demo.main"
VIEWER = "src.tests.sketch_demo.viewer.main"
REFUSAL = "src.tests.sketch_refusal.main"
REOPEN = {"tests/reopen": "src.tests.reopen.main", "apps/gpu": GPU}
for name in ("clip", "owner", "worker", "pad"):
    REOPEN[f"tests/reopen/{name}"] = f"src.tests.reopen.{name}.main"
CASES = {HOME, SKETCH, GPU, GATEWAY, GALLERY, DEMO, VIEWER, REFUSAL, *REOPEN.values()}


def recovery(binary):
    # Preserve the names checked by tests/sketch.py as clients leave
    # and rejoin. The only binaries admitted are from this backend.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base = Path(tmp).relative_to(ROOT)
        (base / "apps").mkdir()
        (base / "tests/sketch_demo").mkdir(parents=True)
        for name, target in [(DEMO, "tests/sketch_demo"), (VIEWER, "tests/sketch_demo/viewer"),
                             (REFUSAL, "tests/sketch_refusal"), (GPU, "apps/gpu"), (GATEWAY, "apps/gateway")]:
            (base / f"{target}.g.bin").hardlink_to(binary(name))
        sketch.demo("sketch_demo", sketch.outage, None, base=base)
        sketch.demo("sketch_refusal", sketch.refused, None, base=base)
        share = Path(tmp) / "share"
        (share / "apps").mkdir(parents=True)
        (share / "tests/reopen").mkdir(parents=True)
        for target, name in REOPEN.items():
            (share / f"{target}.g.bin").hardlink_to(binary(name))
        reopen.exercise(Path(tmp), base="/garden")


def run(directory, versions):
    instance = runpy.run_path(str(ROOT / "tests/source-runtime.py"))["instance"]
    reference = None
    for version in versions:
        def binary(name):
            return directory / f"{name}{version}.bin"

        recovery(binary)
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            profile = Path(tmp)
            with instance(profile, BUILD) as (_, console, garden):
                def launch():
                    garden("boot", "offscreen=1", "network=0", "service=0", "home=0",
                           "gateway=1", "source=2", "gpu=3", binary(HOME), binary(GATEWAY),
                           "_build/apps/source.bin", binary(GPU))
                    wait(lambda: "home: on screen" in console.read_text(), "Home frame")

                def canvas():
                    return re.search(r'cell/\d+/node/\d+ box at \S+ \S+ visible (\d+),(\d+) 512x512 image',
                                     garden("tree"))

                def open_client():
                    result = garden("start", key, "sketch", "client")
                    assert "first frame" in result, result
                    return tuple(map(int, wait(canvas, "Sketch canvas").groups()))

                def pixels(x, y):
                    garden("input", "move 5 5")
                    path = profile / "sheet.png"
                    garden("shot", str(x), str(y), "512", "512", "-f", path)
                    pixel = png(path)
                    return bytes(c for j in range(512) for i in range(512) for c in pixel(i, j))

                try:
                    launch()
                    key = sha256(binary(SKETCH).read_bytes()).hexdigest()
                    assert key in garden("push", binary(SKETCH))
                    x, y = open_client()
                    blank = pixels(x, y)
                    assert blank == b"\xff" * len(blank)
                    garden("input", f"move {x+42} {y+209}", "down left", f"move {x+300} {y+209}", "up left")

                    def stroke():
                        data = pixels(x, y)
                        index = 3 * (512 * 209 + 104)
                        r, g, b = data[index:index+3]
                        if b > g > r:
                            return data

                    first = wait(stroke, "blue stroke")
                    assert ": fault:" not in console.read_text()
                    garden("halt")
                    launch()
                    assert pixels(*open_client()) == first
                    reference = reference or first
                    assert reference == first
                    gallery = sha256(binary(GALLERY).read_bytes()).hexdigest()
                    assert gallery in garden("push", binary(GALLERY))
                    garden("start", gallery, "gallery", "client")
                    wait(lambda: "gallery: on screen" in console.read_text(), "Gallery frame")
                    assert ": fault:" not in console.read_text()
                    print("Home reopened Sketch", binary(HOME), sha256(first).hexdigest(), flush=True)
                except BaseException:
                    print(console.read_text(errors="replace")[-2200:])
                    raise
    return sha256(reference).hexdigest()
