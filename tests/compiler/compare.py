"""N8.7. Compare installed and frozen-source jobs on identical offline stores."""
import json
from pathlib import Path
import re
import shutil
import tempfile
import time

import source


def compare(profile, build, runtime):
    tree = profile / "src"
    shutil.copytree(source.ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    disk = profile / "disk.img"
    cold = profile / "cold"
    cases = ("tests.hello.main", "sys.home.main")
    keys, outputs, trailers = {}, {}, {}

    def boot(garden):
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    with runtime["instance"](profile, build) as (_, _, garden):
        boot(garden)
        print(garden("src", "import", tree), flush=True)
        for case in cases:
            ids = re.findall(runtime["HASH"], garden("src", "hash", "main", case))
            print(case, ids, flush=True)
            keys[case] = ids[1]
        garden("halt")
        disk.replace(cold)

    # Warm up and save a separate authenticated cache for each
    # compiler. Alternate compilers and rotate the order of programs.
    for sample in range(11):
        order = ("frozen", "installed") if sample % 2 else ("installed", "frozen")
        for version in order:
            native = version == "frozen"
            cached = profile / version
            # The instance helper creates a new disk exclusively. Keep the
            # private profile and its key across both authenticated boots.
            disk.unlink(missing_ok=True)
            with runtime["instance"](profile, build if native else source.BUILD) as (_, console, garden):
                def run(case, mode):
                    start = console.stat().st_size
                    then = time.perf_counter_ns()
                    path = garden("src", "build", case)
                    data = Path(path.splitlines()[-1]).read_bytes()
                    digest = source.digest(data).hex()
                    assert data[-140:-132] == b"GRNPRG4\0" and data[-132:-100].hex() == keys[case]
                    assert trailers.setdefault(case, data[-140:]) == data[-140:]
                    assert outputs.setdefault((case, version), digest) == digest
                    ns = time.perf_counter_ns() - then
                    log = console.read_bytes()[start:]
                    assert log.count(b"native: build ") == int(mode == "build" and native), log[-1000:]
                    assert log.count(b"cc-service: build ") == int(mode == "build" and not native), log[-1000:]
                    rss = re.findall(rb"reaped KiB (\d+)", log)
                    assert len(rss) == int(native and mode == "build")
                    row = dict(case=case, version=version, sample=sample, mode=mode,
                               ns=ns, size=len(data), digest=digest)
                    if rss:
                        row["rss"] = int(rss[0])
                    print(json.dumps(row), flush=True)

                for mode in ("build", "hit"):
                    shutil.copyfile(cold if mode == "build" else cached, disk)
                    boot(garden)
                    for case in cases if sample % 4 < 2 else reversed(cases):
                        run(case, mode)
                        if mode == "hit":
                            run(case, "warm")
                    garden("halt")
                    if mode == "build" and not sample:
                        shutil.copyfile(disk, cached)


if __name__ == "__main__":
    with source.fixture(measured=True, frozen=True) as (runtime, build):
        tool = source.image(build, source.MAC, "frozen", measured=True)
        print("toolchain", tool.hex(), "image", (build / "initramfs.cpio").stat().st_size,
              "compiler", (source.MAC / "frozen.bin").stat().st_size)
        # The installed runner cannot authenticate a profile inside
        # the checkout it shares with the guest.
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            compare(Path(tmp).resolve(), build, runtime)
