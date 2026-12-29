#!/usr/bin/env python3
"""From a built Garden root, run the ordinary selector control on a disposable disk."""
from pathlib import Path
import shutil
import signal
import time
import subprocess
import tempfile


def exercise(work):
    tree = work / "src"
    shutil.copytree("src", tree)
    shutil.copyfile(Path(__file__).with_suffix(".g"), tree / "tests/ordinary.g")
    source = work / "app.c"
    with source.open("wb") as out:
        subprocess.run(["_build/lang", "build", tree, "tests.ordinary.main"], stdout=out, check=True)
    subprocess.run(["_build/app-backend", "--direct", "_build/app.env", source, work], check=True)
    disk = work / "disk.img"
    with disk.open("wb") as f:
        f.truncate(256 << 20)
    for i, step in enumerate(("race", "forks", "bytes", "selection", "restart")):
        ids = f"{max(2, i*100)}-{i*100+99}"
        command = [
            "_build/vzrun", "_build/linux/Image", "_build/initramfs.cpio",
            "console=hvc0 share=garden driver_async_probe=virtio-pci fs=0 fsclient=1 "
            f"fsids={ids} first=2 -- /garden/_build/apps/fs.g.bin /garden/{work}/app.bin /garden/_build/apps/init.bin",
            "2048", "4", f"share={Path.cwd()}", f"disk={disk}",
        ]
        marker = f"ordinary {step} passed"
        console = work / "console"
        with console.open("wb") as out:
            vm = subprocess.Popen(command, stdout=out, stderr=subprocess.STDOUT)
            try:
                if step in ("forks", "bytes", "selection"):
                    deadline = time.monotonic() + 90
                    while vm.poll() is None and time.monotonic() < deadline:
                        if marker in console.read_text(errors="replace"):
                            vm.kill()
                            break
                        time.sleep(.02)
                    expected = -signal.SIGKILL
                else:
                    expected = 0
                code = vm.wait(90)
            finally:
                if vm.poll() is None:
                    vm.kill()
                    vm.wait()
        log = console.read_text(errors="replace")
        if code != expected or marker not in log or (not code and "bedrock: cell 1: exit 0:" not in log):
            raise RuntimeError(log[-5000:])
        for line in log.splitlines():
            if "ordinary " in line:
                print(line, flush=True)
        subprocess.run(["_build/storeverify", disk], check=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="_build") as directory:
        exercise(Path(directory).resolve().relative_to(Path.cwd()))
