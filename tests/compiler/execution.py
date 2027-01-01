"""Alternate native and C images after program.py."""
from hashlib import sha256
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
from time import perf_counter_ns

from desktop_case import BUILD, GATEWAY, GPU, HOME, ROOT, SKETCH, wait
import hello
import suite


def trial(instance, sample, version):
    backend = "C" if version else "native"

    def binary(entry):
        return suite.OUT / f"{entry}{version}.bin"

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
            assert "native: build" not in text, text[-1200:]
    print(json.dumps(dict(sample=sample, backend=backend,
                          sync_ns=sync, batch_ns=batch, home_ns=home, sketch_ns=sketch)), flush=True)


if __name__ == "__main__":
    instance = runpy.run_path(str(ROOT / "tests/source-runtime.py"))["instance"]
    for sample in range(11):
        for version in (("", ".control") if sample % 2 else (".control", "")):
            trial(instance, sample, version)
