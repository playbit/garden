"""N8.7. Compare installed and frozen-source jobs on identical offline stores."""
import json
from pathlib import Path
import re
import shutil
import tempfile
import time

import source

OUT = source.BUILD / "native/qualification"


def compare(profile, build, runtime, tool):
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
            directory = OUT / version
            directory.mkdir(parents=True, exist_ok=True)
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
                    jobs = re.findall(rb"native: build (\w+) (\w+)", log)
                    expected = [(keys[case].encode(), tool.hex().encode())]
                    assert jobs == (expected if mode == "build" and native else []), log[-1000:]
                    assert log.count(b"cc-service: build ") == int(mode == "build" and not native), log[-1000:]
                    assert b"native: runtime" not in log
                    if not sample and mode == "build":
                        (directory / (case + ".bin")).write_bytes(data)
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
                    if mode == "build":
                        # Runtime requests always compile. Init returns the
                        # content hash after verifying and saving the page.
                        start = console.stat().st_size
                        then = time.perf_counter_ns()
                        digest = garden("src", "runtime")
                        ns = time.perf_counter_ns() - then
                        assert re.fullmatch(runtime["HASH"], digest)
                        assert outputs.setdefault(("runtime", version), digest) == digest
                        log = console.read_bytes()[start:]
                        assert log.count(b"native: runtime") == int(native)
                        assert log.count(b"cc-service: build ") == int(not native)
                        assert b"native: build " not in log
                        print(json.dumps(dict(case="runtime", version=version, sample=sample,
                                              mode=mode, ns=ns, digest=digest)), flush=True)
                    garden("halt")
                    if mode == "build" and not sample:
                        shutil.copyfile(disk, cached)


if __name__ == "__main__":
    with source.fixture(measured=True, target="guest-frozen") as (runtime, build):
        tool = source.image(build, source.MAC, "frozen", measured=True)
        for path, sdk in ((source.BUILD, "cc-files.digest"), (build, "identity")):
            reader = (path / "apps/source.bin").read_bytes()
            identity = source.toolchain(reader, (path / sdk).read_bytes())
            assert (identity == tool) == (path == build)
            print("toolchain", identity.hex(), "image", (path / "initramfs.cpio").stat().st_size,
                  "Source", len(reader))
        # The installed runner cannot authenticate a profile inside
        # the checkout it shares with the guest.
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            compare(Path(tmp).resolve(), build, runtime, tool)
