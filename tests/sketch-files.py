#!/usr/bin/env python3
"""Pin Sketch, save two drawings, move main and cut power during a later save."""
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(tmp):
    socket = BUILD / (tmp.name + ".sock")
    disk = tmp / "disk"
    with disk.open("xb") as f:
        f.truncate(2 << 30)
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns("c", "tests", ".base"))

    def garden(op, *args):
        return subprocess.check_output([BUILD / "garden", op, "-n", tmp.name, *args],
                                       cwd=ROOT, text=True, timeout=120)

    for phase in ("install", "save", "cut", "recover"):
        gateway = "/garden/_build/apps/gateway.g.bin" if phase == "install" else "/garden/_build/tests/sketch_files.g.bin"
        fs = "/garden/_build/installed-blobs/fs.g.bin" if phase == "save" else "/garden/_build/apps/fs.g.bin"
        line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 fs=2 first=3 -- "
                + gateway + f" /garden/_build/apps/source.bin {fs} /garden/_build/apps/init.bin")
        log = tmp / phase
        with log.open("wb") as out:
            vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                   line, "4096", "4", f"share={ROOT}", f"disk={disk}", f"agent={socket}"],
                                  cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 120
            while True:
                text = log.read_text(errors="replace")
                assert vm.poll() is None and time.monotonic() < deadline
                assert "assert failed" not in text and "panic:" not in text and ": fault:" not in text
                if phase == "cut":
                    if "named: publishing" in text:
                        vm.kill()
                        assert vm.wait(10) == -signal.SIGKILL
                        break
                    time.sleep(.002)
                elif socket.exists() and (phase == "install" or "named: saved" in text or "named: recovered" in text):
                    if not subprocess.run([BUILD / "garden", "ping", "-n", tmp.name],
                                          cwd=ROOT, capture_output=True, timeout=30).returncode:
                        break
                else:
                    time.sleep(.05)
            if phase == "install":
                garden("src", "import", tree)
                pin = garden("src", "hash", "main", "sketch.open_file").split()[0]
            elif phase == "save":
                assert garden("src", "status", pin).startswith("installed ")
                assert "named: alias, rename, duplicate, stale owner and retry passed" in text
                client = tree / "sketch/client.g"
                client.write_text(client.read_text().replace('ui.title "Sketch"', 'ui.title "Sketch 2"'))
                garden("src", "import", tree)
                assert garden("src", "hash", "main", "sketch.open_file").split()[0] != pin
            else:
                assert f"named: reopened {pin}" in text
                if phase == "recover":
                    assert garden("src", "status", pin).startswith("installed ")
                    assert "program.g.bin" in garden("build", pin)
            if phase != "cut":
                garden("halt")
                assert vm.wait(timeout=15) == 0
            print(phase, *[line for line in text.splitlines() if line.startswith("named:")], sep="\n", flush=True)
        except Exception:
            print(log.read_text(errors="replace")[-5000:])
            raise
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="named") as directory:
        exercise(Path(directory))
