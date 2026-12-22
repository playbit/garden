"""N8.0. Freeze checked input once, then rebuild in isolated Garden cells."""
import os
import re
import struct
import subprocess
import sys
import time
from pathlib import Path

import linker
import source
import test

DIR = test.BUILD / "bootstrap"
PARENT = Path("_build/tests/compiler/bootstrap.g.bin")
SEED = PARENT.with_name("rebuild.g.bin")


def checked(name):
    path = DIR / (name + ".in")
    start = time.perf_counter_ns()
    with subprocess.Popen([test.BUILD / "export", "--program", "src", name, path]) as child:
        _, status, usage = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
        assert child.returncode == 0, name
    elapsed = time.perf_counter_ns() - start
    data = path.read_bytes()
    print("host export", name, elapsed, "ns", usage.ru_maxrss, "RSS bytes", len(data), source.digest(data).hex())
    return data


def image():
    listing = Path("_build/initramfs.list").read_text()
    assert "file /init _build/bedrock " in listing
    path = DIR / "image.list"
    path.write_text(listing.replace("file /init _build/bedrock ", "file /init _build/native/measure-bedrock "))
    with (DIR / "image.cpio").open("wb") as out:
        subprocess.run(["_build/linux/gen_init_cpio", path], check=True, stdout=out)
    return DIR / "image.cpio"


def main(source_driver=None):
    DIR.mkdir(exist_ok=True, parents=True)
    subprocess.run([*source.MAKE, "guest-input", "_build/native/export",
                    "_build/native/measure-bedrock"], check=True)
    target = (test.BUILD / "target.bin").read_bytes()
    page = (test.BUILD / "linker/runtime.bin").read_bytes()
    sdk = (test.BUILD / "guest/sdk").read_bytes()
    initrd = image()

    files = []
    for path in ("objects", "support"):
        if path == "support":
            files.append(b"")
        for obj in (test.BUILD / "linker" / path).read_text().splitlines():
            data = Path(obj).read_bytes()
            files.append(data)
            print(obj, len(data), source.digest(data).hex())
    assert linker.bundle(files) == sdk
    for label, data in (("target", target), ("page", page), ("sdk", sdk)):
        print(label, len(data), source.digest(data).hex())

    def program(name, writer=False):
        body = checked(name)
        return target + bytes([1, writer]) + struct.pack("<III56x", len(body), len(page), len(sdk)) + body + page + sdk

    jobs = {"driver": program("tests.compiler.rebuild.main")}
    for label, text in (("stock", test.STOCK), ("edited", test.EDITED)):
        body = test.export(DIR / label, text)
        jobs[label] = target + bytes(2) + struct.pack("<I64x", len(body)) + body
    for name in ("tests.hello", "sketch", "sys.home", "sys.quic", "sys.gpu", "sys.vault", "sys.compositor"):
        jobs[name] = program(name + ".main", name in ("sketch", "sys.home", "sys.vault"))
    hello = jobs["tests.hello"][104:-len(page)-len(sdk)]
    reference = {}
    fixtures = []

    stages = [SEED, *(DIR / f"{i}.bin" for i in range(1, 4))]
    if source_driver is not None:
        stages.append(source_driver)

    def exercise(i, sample=None):
        stage = stages[i]
        print("stage", i, stage, stage.stat().st_size, source.digest(stage.read_bytes()).hex())
        results = []

        def replay(*args, **kwargs):
            result = linker.link(*args, **kwargs)
            results.append(result)
            return result

        def run(peer):
            for name, data in jobs.items():
                output = test.exchange(peer, data, linker.PROGRAM_MAX)
                if sample is None:
                    print(name, len(output), source.digest(output).hex())
                    if name == "driver" and i < 3:
                        (DIR / f"{i+1}.bin").write_bytes(output)
                assert reference.setdefault(name, output) == output, name
            if sample is None:
                linker.invalid(peer, target, files, page, hello, replay)

        # Select the exact file under the same checked program and boot keys.
        if i:
            stage.with_suffix(".deps").write_bytes(SEED.with_suffix(".deps").read_bytes())
        selection = subprocess.check_output([sys.executable, "tools/selection.py", "0", PARENT, "--bind",
                                             f"tests.compiler.rebuild.main={stage}"], text=True).strip()
        log = test.session(run, parent=PARENT, selection=selection, image=initrd)
        if sample is None:
            if i == 0:
                fixtures.extend(results)
            assert results == fixtures, i
        elapsed = re.findall(rb"bootstrap ns (\d+)", log)
        rss = re.findall(rb"reaped KiB (\d+)", log)
        assert len(elapsed) == len(jobs) + len(results) and len(rss) == len(elapsed) + 2, log
        for name, ns, kib in zip(jobs, elapsed, rss):
            print("sample", sample, i, name, int(ns), "ns", int(kib), "KiB")
        print("parent", int(rss[-2]), "KiB")

    for i in range(len(stages)):
        exercise(i)
    assert (DIR / "2.bin").read_bytes() == (DIR / "3.bin").read_bytes()
    assert reference["stock"] != reference["edited"]
    print("N8.0: all stages agree on", len(jobs), "builds and", len(fixtures), "linker cases")
    if sys.argv[1:] == ["--measure"]:
        for sample in range(11):
            for i in ((0, 3) if sample % 2 == 0 else (3, 0)):
                exercise(i, sample)


if __name__ == "__main__":
    main()
