"""Review Weather 100, A3 and B2 in Garden, then lose power and finish it."""
from concurrent.futures import ThreadPoolExecutor
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
FILES = "prog0=/garden/_build/tests/review_files.g.bin "


def build_a_program(tmp, name):
    """At the usual memory size, a review must leave the compiler room for a build of this tree."""
    tree = tmp / "src"
    shutil.copytree(ROOT / "src", tree, ignore=shutil.ignore_patterns(".base"))
    for args in (["import", tree], ["build", "tests.hello.main"]):
        done = subprocess.run([BUILD / "garden", "src", args[0], "-n", name, *args[1:]], cwd=ROOT,
                              capture_output=True, text=True, timeout=150)
        assert done.returncode == 0, (args, done.stdout, done.stderr)
    print("review: built a program afterwards")


def boot(tmp, program, phase, power_cut=False, until="review: passed", project="", then=None):
    # Short, since a socket path has 104 bytes, and different for each program.
    name = f"{tmp.name}{program[-4:]}{phase}"
    socket, disk, log = BUILD / (name + ".sock"), tmp / (program + ".disk"), tmp / name
    if not disk.exists():
        with disk.open("wb") as f:
            f.truncate(1 << 30)
    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 fs=2 first=3 "
            f"{project}-- /garden/_build/tests/{program}.g.bin /garden/_build/apps/source.bin /garden/_build/apps/fs.g.bin /garden/_build/apps/init.bin")
    with log.open("wb") as out:
        vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                               line, "2048", "4", f"share={ROOT}", f"disk={disk}", f"agent={socket}"],
                              cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 120
        while until not in (text := log.read_text(errors="replace")):
            assert vm.poll() is None, f"the instance ended with {vm.poll()}"
            # The kernel prints "default:" when its console replays the early log.
            assert ": fault:" not in text, "a cell faulted"
            assert time.monotonic() < deadline, "no answer in two minutes"
            time.sleep(.1)
        if then:
            then(tmp, name)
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
    """Each start is the other computer. Both journals are on one disk."""
    first = boot(tmp, "review_restart", 1, power_cut=True, project=FILES)
    assert "review: 2 open questions in 1 comparisons" in first
    second = boot(tmp, "review_restart", 2, project=FILES)
    assert "review: 1 open questions in 2 comparisons" in second
    third = boot(tmp, "review_restart", 3, project=FILES)
    assert "read the reviewed hash on the first computer" in third
    # No Mac directory was ever read. The hash is on Garden's own disk.
    fourth = boot(tmp, "review_restart", 4, until=": exit 337:")
    assert "review: launched by the reviewed hash" in fourth
    return first + second + third + fourth


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="review") as directory:
        tmp = Path(directory)
        with ThreadPoolExecutor() as pool:
            for run in [pool.submit(boot, tmp, "source_review", 1, then=build_a_program),
                        pool.submit(restart, tmp),
                        pool.submit(boot, tmp, "review_apart", 1, project=FILES),
                        pool.submit(boot, tmp, "review_joins", 1, project=FILES),
                        pool.submit(boot, tmp, "review_long", 1, project=FILES)]:
                print(run.result(), end="")
