"""Alternate native and C images after program.py, corpus.py or compare.py."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import runpy
import subprocess
import tempfile
from time import perf_counter_ns

from desktop_case import BUILD, GATEWAY, GPU, HOME, ROOT, SKETCH, wait
import compare
import hello
import suite


CONTROLS = {
    "src.tests.hello.main": "tests/hello.g.bin",
    HOME: "apps/home.g.bin",
    GATEWAY: "apps/gateway.g.bin",
    GPU: "apps/gpu.g.bin",
    SKETCH: "programs/sketch.g.bin",
}
CORPUS = Path("_build/native/corpus")


def trial(instance, sample, version, source=False, installed=False):
    if installed:
        backend = "llvm" if version else "installed"
    else:
        backend = "C" if version else "native"

    def binary(entry):
        if installed:
            if entry in (HOME, "src.tests.hello.main"):
                path = compare.OUT / backend
                return (path / (entry.removeprefix("src.") + ".bin")).relative_to(ROOT)
            # Keep the same companion cells in both measurements.
            return Path("_build") / CONTROLS[entry]
        if not source:
            return suite.OUT / f"{entry}{version}.bin"
        native = CORPUS / f"{entry}.bin"
        control = Path("_build") / CONTROLS[entry]
        return control if version else native

    # Only the guest clocks time the ring operations. Exclude VM startup.
    log = subprocess.check_output(["./run.sh", "incognito=1", binary("src.tests.hello.main")],
                                  text=True, timeout=90)
    match = hello.HELLO.search(log)
    assert match and ": fault:" not in log and "bedrock: cell 0: exit 0:" in log, log[-1200:]
    sync, batch = int(match[3]), int(match[6])

    # Start a fresh profile for each image. Time the user's boot request
    # through Home's first frame, including VM startup and the CLI.
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        with instance(Path(tmp), BUILD) as (_, console, garden):
            start = perf_counter_ns()
            garden("boot", "offscreen=1", "network=0", "service=0", "home=0", "gateway=1",
                   "source=2", "gpu=3", binary(HOME), binary(GATEWAY),
                   "_build/apps/source.bin", binary(GPU))
            wait(lambda: "home: on screen" in console.read_text(), "Home frame")
            home = perf_counter_ns() - start
            if installed:
                cells = garden("cells")
                held = re.search(r"^cell 0: .*; ([\d.]+) of [\d.]+ MiB held", cells, re.M)
                text = console.read_text()
                assert held and ": fault:" not in text, cells
                assert "cc-service: build" not in text and "native: build" not in text, text[-1200:]
                print(json.dumps(dict(sample=sample, backend=backend,
                                      sync_ns=sync, batch_ns=batch, home_ns=home,
                                      home_mib=float(held[1]))), flush=True)
                return

            # Supply the exact bytes before starting the client timer.
            key = sha256(binary(SKETCH).read_bytes()).hexdigest()
            pushed = garden("push", binary(SKETCH))
            assert key in pushed, pushed
            start = perf_counter_ns()
            result = garden("start", key, "sketch", "client")
            assert "first frame" in result, result
            wait(lambda: "512x512 image" in garden("tree"), "Sketch canvas")
            sketch = perf_counter_ns() - start
            text = console.read_text()
            assert ": fault:" not in text, text[-1200:]
            assert "cc-service: build" not in text and "native: build" not in text, text[-1200:]
    print(json.dumps(dict(sample=sample, backend=backend,
                          sync_ns=sync, batch_ns=batch, home_ns=home, sketch_ns=sketch)), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group()
    inputs.add_argument("--source", action="store_true", help="compare the source corpus with gmake outputs")
    inputs.add_argument("--installed", action="store_true", help="run the two sets of Hello and Home from compare.py")
    args = parser.parse_args()
    instance = runpy.run_path(str(ROOT / "tests/source-runtime.py"))["instance"]
    if args.installed:
        for name in ("tests.hello.main", "sys.home.main"):
            control = (BUILD / CONTROLS["src." + name]).read_bytes()
            for variant in ("installed", "llvm"):
                image = (compare.OUT / variant / (name + ".bin")).read_bytes()
                assert image[-140:] == control[-140:] and image[-140:-132] == b"GRNPRG4\0", name
                assert image[20:56] == control[20:56], name
    elif args.source:
        for name, file in CONTROLS.items():
            native = (CORPUS / f"{name}.bin").read_bytes()
            control = (Path("_build") / file).read_bytes()
            assert native[-140:] == control[-140:] and native[-140:-132] == b"GRNPRG4\0", name
    for sample in range(11):
        for version in (("", ".control") if sample % 2 else (".control", "")):
            trial(instance, sample, version, args.source, args.installed)
