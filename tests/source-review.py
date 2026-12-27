"""Compare Weather 100, A3 and B2 by definition in Garden's own Source cell."""
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(tmp):
    name = tmp.name
    socket, disk, log = BUILD / (name + ".sock"), tmp / "disk", tmp / "log"
    with disk.open("wb") as f:
        f.truncate(1 << 30)
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 first=2 -- "
            "/garden/_build/tests/source_review.g.bin /apps/source.bin /apps/init.bin")
    with log.open("wb") as out:
        vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                               line, "4096", "4", f"share={ROOT}", f"disk={disk}", f"agent={socket}"],
                              cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
    try:
        until = time.monotonic() + 60
        while "review: passed" not in (text := log.read_text(errors="replace")):
            assert vm.poll() is None, f"the instance ended with {vm.poll()}"
            assert "fault:" not in text, "a cell faulted"
            assert time.monotonic() < until, "no answer in a minute"
            time.sleep(.1)
        subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, check=True, timeout=30)
        assert vm.wait(timeout=15) == 0
        print("".join(line for line in text.splitlines(True) if "review:" in line), end="")
    except Exception:
        print(log.read_text(errors="replace")[-5000:])
        raise
    finally:
        if vm.poll() is None:
            vm.kill()
            vm.wait()
        socket.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="review") as directory:
        exercise(Path(directory))
