"""Review Weather 100, A3 and B2 in Garden, then lose power and finish it."""
from concurrent.futures import ThreadPoolExecutor
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def boot(tmp, program, phase, power_cut=False, until="review: passed"):
    name = f"{tmp.name}{program[0]}{program[-1]}{phase}"
    socket, disk, log = BUILD / (name + ".sock"), tmp / (program + ".disk"), tmp / name
    if not disk.exists():
        with disk.open("wb") as f:
            f.truncate(1 << 30)
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 fs=2 first=3 -- "
            f"/garden/_build/tests/{program}.g.bin /apps/source.bin /apps/fs.g.bin /apps/init.bin")
    with log.open("wb") as out:
        vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                               line, "4096", "4", f"share={ROOT}", f"disk={disk}", f"agent={socket}"],
                              cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 60
        while until not in (text := log.read_text(errors="replace")):
            assert vm.poll() is None and "fault:" not in text and time.monotonic() < deadline
            time.sleep(.1)
        if not power_cut:
            subprocess.run([BUILD / "garden", "halt", "-n", name], cwd=ROOT, check=True, timeout=30,
                           stdout=subprocess.DEVNULL)
            assert vm.wait(timeout=15) == 0
        return "".join(line for line in text.splitlines(True) if line.startswith("review:") or ": exit " in line)
    except Exception:
        print(log.read_text(errors="replace")[-5000:])
        raise
    finally:
        if vm.poll() is None:
            vm.kill()
            vm.wait()
        socket.unlink(missing_ok=True)


def restart(tmp):
    first = boot(tmp, "review_restart", 1, power_cut=True)
    assert "prepared a candidate with two questions" in first
    second = boot(tmp, "review_restart", 2)
    assert "compared again after the target moved" in second
    # No Mac directory was ever read. The hash is on Garden's own disk.
    third = boot(tmp, "review_restart", 3, until=": exit 337:")
    assert "review: launched by the reviewed hash" in third
    return first + second + third


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="review") as directory:
        tmp = Path(directory)
        with ThreadPoolExecutor() as pool:
            for run in [pool.submit(boot, tmp, "source_review", 1), pool.submit(restart, tmp)]:
                print(run.result(), end="")
