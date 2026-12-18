"""Compare native Source jobs with verified local hits on disposable stores.

Run after gmake. Lines for sample -1 seed an authenticated cache and
sample 0 warms the two paths. Compare samples 1 through 10 by case.
"""
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile
import time

import source

CASES = ("probe.main", "tests.hello.main", "sys.vault.main", "sys.gpu.main",
         "sys.quic.main", "sketch.main", "sys.compositor.main", "sys.home.main")


def measure(profile, build, runtime, tool):
    tree = profile / "src"
    shutil.copytree(source.ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    (tree / "probe.g").write_text('fn main = print "test\\n"\n')
    with runtime["instance"](profile, build) as (_, console, garden):
        def boot():
            garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
                   "_build/apps/gateway.g.bin", "_build/apps/source.bin")

        boot()
        print(garden("src", "import", tree))
        keys = {case: re.findall(runtime["HASH"], garden("src", "hash", "main", case))[1]
                for case in CASES}
        garden("halt")
        disk = profile / "disk.img"
        cold, cached = profile / "cold", profile / "cached"
        shutil.copyfile(disk, cold)
        digests = {}

        def run(case, mode, sample):
            pos = console.stat().st_size
            start = time.perf_counter_ns()
            result = garden("src", "build", case)
            data = Path(result.splitlines()[-1]).read_bytes()
            digest = hashlib.sha256(data).hexdigest()
            assert data[-140:-132] == b"GRNPRG4\0" and data[-132:-100].hex() == keys[case]
            assert digests.setdefault(case, digest) == digest
            elapsed = time.perf_counter_ns() - start
            lines = console.read_bytes()[pos:]
            jobs = re.findall(rb"native: build ([a-f0-9]{64}) ([a-f0-9]{64})", lines)
            expected = [(keys[case].encode(), tool.hex().encode())] if mode == "build" else []
            assert jobs == expected and b"cc-service: build " not in lines, lines
            rss = re.findall(rb"reaped KiB (\d+)", lines)
            assert len(rss) == len(jobs), lines
            row = dict(case=case, mode=mode, sample=sample, program=keys[case],
                       ns=elapsed, bytes=len(data), digest=digest)
            if rss:
                row["rss"] = int(rss[0])
            print(json.dumps(row), flush=True)

        # Restore only this test's halted disk, retaining its profile key.
        # Change which program goes first, in the same order within a pair.
        for i in range(-1, 11):
            for mode in (("hit", "build") if i > 0 and i % 2 else ("build", "hit")):
                shutil.copyfile(cold if mode == "build" else cached, disk)
                boot()
                rotate = max(i, 0) % len(CASES)
                for case in CASES[rotate:] + CASES[:rotate]:
                    run(case, mode, i)
                    if mode == "hit":
                        run(case, "warm", i)
                garden("halt")
                if mode == "build" and i == -1:
                    shutil.copyfile(disk, cached)


if __name__ == "__main__":
    with source.fixture(measured=True) as (runtime, build):
        tool = source.image(build, source.MAC, "normal", measured=True)
        print("toolchain", tool.hex(), "image", (build / "initramfs.cpio").stat().st_size,
              "compiler", (source.MAC / "normal.bin").stat().st_size)
        with tempfile.TemporaryDirectory(dir=source.BUILD) as tmp:
            measure(Path(tmp), build, runtime, tool)
