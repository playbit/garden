#!/usr/bin/env python3
"""Time recordread as an archive's index grows, count the blocks it loads, and time a project's mount."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def boot(disk, words, programs):
    log = subprocess.run([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                          f"console=hvc0 share=garden driver_async_probe=virtio-pci {words} -- {programs} /apps/init.bin",
                          "2048", "4", f"share={ROOT}", f"disk={disk}"],
                         cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         timeout=100).stdout.decode(errors="replace")
    lines = [line for line in log.splitlines() if line.startswith("record_")]
    assert lines and "assert failed" not in log and "panic" not in log, log[-5000:]
    lines += [line for line in log.splitlines() if "first accesses" in line]
    return lines


def lookups(disk, _):
    words = "fs=0 first=1 fsids=2-100"
    lines = boot(disk, words, "/tests/record_lookup.g.bin")
    cold = boot(disk, words, "/tests/record_lookup.g.bin")
    # Init starts the program again when it ends. Each run looks up 64 records,
    # whose own blocks have to be loaded, and 64 keys that name none.
    runs = sum(" records, absent " in line for line in cold)
    loads = int(re.search(r"(\d+) blocks were loaded into a unit", cold[-1])[1])
    return lines + cold, 0 < loads < runs * 128


def project(disk, service):
    words = "fs=0 fsclient=1 first=2 fsids=project:" + "5a" * 16
    lines = boot(disk, words + ":2-600", f"{service} /tests/record_project.g.bin")
    for _ in range(3):
        lines += boot(disk, words, f"{service} /tests/record_project.g.bin")
    return lines, True


def main():
    service = sys.argv[1] if len(sys.argv) > 1 else "/apps/fs.g.bin"
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="lookup-") as temp, ThreadPoolExecutor() as pool:
        runs = []
        for run in (lookups, project):
            disk = Path(temp) / f"{run.__name__}.img"
            with disk.open("wb") as out:
                out.truncate(256 << 20)
            runs.append(pool.submit(run, disk, service))
        results = [run.result() for run in runs]
        print("\n".join(line for lines, _ in results for line in lines))
        assert all(few for _, few in results), "a lookup loads the index again"


if __name__ == "__main__":
    main()
