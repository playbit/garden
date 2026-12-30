#!/usr/bin/env python3
"""Start Garden again on the disk of a VM that was just killed.

Virtualization.framework's helper holds the disk until it ends, after the
killed vzrun. Here it is paused, as a busy Mac would delay it, until the next
vzrun waits for it. A disk whose VM still runs is refused by name, and the
wait for it ends with the garden boot that asked. The private copy of the boot
files that a verified installation takes is gone once the VM runs, so no kill leaves it.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import signal
import subprocess
import tempfile
import time

BUILD = Path(__file__).resolve().parents[1] / "_build"
UP = "bedrock: cell 0"
WAITING = "vzrun: waiting for another VM to let go of "


class Run:
    def __init__(self, tmp, name, disk, line="first=1 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/init.bin", **env):
        self.log = tmp / f"{name}.log"
        with self.log.open("wb") as out:
            self.vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                        f"console=hvc0 share=garden gateway=0 {line}",
                                        "2048", "2", f"share={BUILD.parent}", f"disk={disk}", f"agent={tmp / name}.a"],
                                       stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
                                       env={**os.environ, **env})

    def text(self):
        return self.log.read_text(errors="replace")

    def wait(self, marker):
        self.until(lambda: marker in self.text())

    def until(self, done):
        until = time.monotonic() + 30
        while not done():
            assert self.vm.poll() is None and time.monotonic() < until, self.text()[-3000:]
            time.sleep(.01)

    def cut(self):
        self.vm.kill()
        self.vm.wait()


def new_disk(tmp, name):
    disk = tmp / f"{name}.img"
    with disk.open("wb") as out:
        out.truncate(256 << 20)
    return disk


def restart(tmp):
    disk = new_disk(tmp, "cut")
    runs = [Run(tmp, "cut", disk)]
    helper = None
    try:
        runs[0].wait(UP)
        helper = int(subprocess.check_output(["lsof", "-nP", "-t", "-a", "-c", "com.apple.Virt", "--", disk], text=True))
        os.kill(helper, signal.SIGSTOP)
        runs[0].cut()
        runs.append(Run(tmp, "next", disk))
        runs[1].wait(WAITING + str(disk))
        os.kill(helper, signal.SIGCONT)
        helper = None
        runs[1].wait(UP)
    finally:
        if helper:
            os.kill(helper, signal.SIGCONT)
        for run in runs:
            run.cut()
    print("Disk restart: the next VM waited for the killed one's helper and started")


def in_use(tmp):
    disk = new_disk(tmp, "used")
    first = Run(tmp, "used", disk)
    try:
        first.wait(UP)
        # What a garden boot runs hears its SIGTERM while it waits.
        ended = Run(tmp, "ended", disk, GARDEN_BOOT_PARENT=str(os.getpid()))
        try:
            ended.wait(WAITING)
            ended.vm.terminate()
            assert ended.vm.wait(5) == 1 and "is in use" not in ended.text(), ended.text()[-3000:]
        finally:
            ended.cut()
        second = Run(tmp, "second", disk)
        try:
            assert second.vm.wait(30) == 1, second.text()[-3000:]
        finally:
            second.cut()
        assert f"vzrun: the disk {disk} is in use" in second.text(), second.text()[-3000:]
        assert first.vm.poll() is None, first.text()[-3000:]
    finally:
        first.cut()
    print("Disk restart: the disk of a VM that runs was refused by name")


def boot_files(tmp):
    temp = Path(subprocess.check_output(["getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip())
    # A verified installation needs a source cell, or a boot with no binaries named.
    run = Run(tmp, "files", new_disk(tmp, "files"),
              "source=1 first=2 -- /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin /garden/_build/apps/init.bin")
    copies = f"vzrun-{run.vm.pid}-*"
    try:
        run.until(lambda: list(temp.glob(copies + "/Image")))
        run.wait(UP)
        run.until(lambda: not list(temp.glob(copies)))
    finally:
        run.cut()
    print("Disk restart: a VM that runs has no boot files left to leave behind")


def main():
    # A socket's path has at most 104 bytes.
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="dr-") as path, ThreadPoolExecutor() as pool:
        for job in [pool.submit(case, Path(path)) for case in (restart, in_use, boot_files)]:
            job.result()


if __name__ == "__main__":
    main()
