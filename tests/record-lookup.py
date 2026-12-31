#!/usr/bin/env python3
"""Time recordread as an index grows, in an archive and in the default store, count the blocks it loads, and time a project's mount."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def boot(disk, words, programs):
    log = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                          f"console=hvc0 share=garden driver_async_probe=virtio-pci {words} -- {programs} /garden/_build/apps/init.bin",
                          "2048", "4", f"share={ROOT}", f"disk={disk}"],
                         cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         timeout=100).stdout.decode(errors="replace")
    lines = [line for line in log.splitlines() if line.startswith("record_")]
    assert lines and "assert failed" not in log and "panic" not in log, log[-5000:]
    lines += [line for line in log.splitlines() if "first accesses" in line]
    return lines


def lookups(disk, last=100):
    words = f"fs=0 first=1 fsids=2-{last}"
    lines = boot(disk, words, "/garden/_build/tests/record_lookup.g.bin")
    cold = boot(disk, words, "/garden/_build/tests/record_lookup.g.bin")
    # Init starts the program again when it ends. Each run looks up 64 records,
    # whose own blocks have to be loaded, and 64 keys that name none.
    runs = sum(" records, absent " in line for line in cold)
    loads = int(re.search(r"(\d+) blocks were loaded into a unit", cold[-1])[1])
    print("\n".join(lines + cold))
    assert 0 < loads < runs * 128, "a lookup loads the index again"


def default_store(disk):
    lookups(disk, 101)


def project(disk):
    words = "fs=0 fsclient=1 first=2 fsids=project:" + "5a" * 16
    programs = "/garden/_build/apps/fs.g.bin /garden/_build/tests/record_project.g.bin"
    boots = [boot(disk, words + ":2-600", programs)] + [boot(disk, words, programs) for _ in range(3)]
    print("\n".join(line for lines in boots for line in lines))
    for word, lines in zip(("made", "opened", "opened", "opened"), boots):
        assert any(line.startswith(f"record_project: {word} 500 saves") for line in lines), f"not {word}"


def main():
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="lookup-") as temp, ThreadPoolExecutor() as pool:
        runs = []
        for run in (lookups, default_store, project):
            disk = Path(temp) / f"{run.__name__}.img"
            with disk.open("wb") as out:
                out.truncate(256 << 20)
            runs.append(pool.submit(run, disk))
        for run in runs:
            run.result()


if __name__ == "__main__":
    main()
