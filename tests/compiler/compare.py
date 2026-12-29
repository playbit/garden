"""N8.7. Compare installed G and LLVM jobs on identical offline stores."""
import json
from pathlib import Path
import re
import shutil
import tempfile
import time

import source

OUT = source.BUILD / "native/qualification"


def compare(profile, builds, runtime, tool):
    tree = profile / "src"
    shutil.copytree(source.ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    disk = profile / "disk.img"
    cold = profile / "cold"
    cases = ("tests.hello.main", "sys.home.main")
    keys, outputs, trailers = {}, {}, {}

    def boot(garden):
        garden("boot", "offscreen=1", "service=0", "network=0", "gateway=0", "source=1",
               "_build/apps/gateway.g.bin", "_build/apps/source.bin")

    with runtime["instance"](profile, builds["installed"]) as (_, _, garden):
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
        order = ("installed", "llvm") if sample % 2 else ("llvm", "installed")
        for version in order:
            native = version == "installed"
            cached = profile / version
            # The instance helper creates a new disk exclusively. Keep the
            # private profile and its key across both authenticated boots.
            disk.unlink(missing_ok=True)
            directory = OUT / version
            directory.mkdir(parents=True, exist_ok=True)
            with runtime["instance"](profile, builds[version]) as (_, console, garden):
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
                    row = dict(case=case, version=version, sample=sample, mode=mode,
                               ns=ns, size=len(data), digest=digest,
                               **source.memory(log, native and mode == "build"))
                    if native and mode == "build":
                        phases = re.findall(rb"native us parse (\d+) check (\d+) code (\d+) link (\d+) bytes (\d+)", log)
                        assert len(phases) == 1 and int(phases[0][-1]) == len(data), log[-1000:]
                        row["us"] = dict(zip(("parse", "check", "code", "link"), map(int, phases[0][:-1])))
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
                                              mode=mode, ns=ns, digest=digest,
                                              **source.memory(log, native))), flush=True)
                    garden("halt")
                    if mode == "build" and not sample:
                        shutil.copyfile(disk, cached)


if __name__ == "__main__":
    with source.fixture(measured=True, target="guest-frozen") as (runtime, build), source.private_build() as llvm:
        builds = {"installed": build, "llvm": llvm}
        tool = source.image(build, source.MAC, "frozen", measured=True)
        control = source.image(llvm, source.MAC, "llvm", measured=True)
        assert tool != control
        for version, identity in (("installed", tool), ("llvm", control)):
            path = builds[version]
            size = (path / "apps/source.bin").stat().st_size
            files = (path / "image.list").read_text().splitlines()
            payload = size + sum(Path(row.split()[2]).stat().st_size for row in files if row.startswith(("file /cc", "file /compiler ")))
            print(version, "toolchain", identity.hex(), "image", (path / "initramfs.cpio").stat().st_size,
                  "Source", size, "payload", payload)
        with tempfile.TemporaryDirectory(dir="/tmp") as tmp:
            compare(Path(tmp).resolve(), builds, runtime, tool)
