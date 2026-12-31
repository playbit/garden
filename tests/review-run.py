"""Run the exact result of a review from Home's place, before it is published."""
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(tmp):
    name, log = tmp.name, tmp / "console"
    tree = tmp / "src"
    tree.mkdir()
    for file in ("prelude.g", "sys.g", "std.g"):
        shutil.copy(ROOT / "src" / file, tree)
    shutil.copytree(ROOT / "src/std", tree / "std")
    disk = tmp / "disk"
    with disk.open("wb") as f:
        f.truncate(1 << 30)
    socket = BUILD / (name + ".sock")

    def garden(op, *args):
        return subprocess.check_output([BUILD / "garden", op, "-n", name, *args], cwd=ROOT, text=True, timeout=90)

    line = ("console=hvc0 share=garden driver_async_probe=virtio-pci compositor=0 gateway=1 source=2 home=3 gpu=4 fs=5 "
            "first=6 -- /garden/_build/apps/compositor.g.bin /garden/_build/apps/gateway.g.bin /garden/_build/apps/source.bin "
            "/garden/_build/tests/review_run.g.bin /garden/_build/apps/gpu.g.bin /garden/_build/apps/fs.g.bin /garden/_build/apps/init.bin")
    with log.open("wb") as out:
        vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio", line, "4096", "4",
                               f"share={ROOT}", f"disk={disk}", f"agent={socket}", "gpu=1"],
                              cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
    try:
        until = time.monotonic() + 120

        def wait(ready):
            while not ready():
                text = log.read_text(errors="replace")
                assert vm.poll() is None, f"the instance ended with {vm.poll()}"
                assert ": fault:" not in text and "panic" not in text, "a cell failed"
                assert time.monotonic() < until, "no answer in time"
                time.sleep(.1)

        wait(lambda: socket.exists() and not subprocess.run(
            [BUILD / "garden", "ping", "-n", name], cwd=ROOT, capture_output=True, timeout=15).returncode)
        garden("src", "import", tree)
        wait(lambda: "review: passed" in log.read_text(errors="replace"))
        text = log.read_text(errors="replace")
        ran = re.findall(r"app: (\d+ \d+)", text)
        # The result twice, although its candidate was edited between. The
        # edit, alone and in a selection of two pieces. Main.
        assert ran == ["22 12", "22 12", "25 12", "25 12", "12 7"], ran
        # A temporary store cannot own a durable child, but its program is ready.
        assert re.findall(r"pair: (\w+)", text) == ["alone"], text[-3000:]
        cells = re.findall(r"^cell (\d+): (preview-\w+),", garden("cells"), re.M)
        # Three tests ran. The next one and Home's STOP ended two of them.
        assert len(re.findall(r"^bedrock: cell \d+: preview-\w+,", text, re.M)) == 9, text[-3000:]
        assert len(cells) == len(set(label for _, label in cells)) == 7, cells
        # An ordinary start would have taken an application pin.
        assert "app/" not in garden("binaries"), garden("binaries")
        for slot, _ in cells:
            caps = garden("caps", slot)
            # Its artwork is memory that it can read and nothing else.
            held = re.findall(r"^slot \d+: (\w+) ([\w|]+)", caps, re.M)
            assert held and all(k in ("Space", "Channel") or (k, r) == ("Memory", "READ") for k, r in held), caps
        # The gateway ends a test with Home's link, and no program that a
        # person runs. A cell of the test that holds its own handle ends too.
        wait(lambda: "kept: child" in log.read_text(errors="replace"))
        assert len(re.findall(r": preview-", garden("cells"))) == 8, garden("cells")
        assert subprocess.run([BUILD / "garden", "thread", "-n", name, "list"], cwd=ROOT, capture_output=True, timeout=30).returncode
        ended = time.monotonic()
        wait(lambda: len(re.findall(r": preview-", garden("cells"))) == 6)
        # Long before its minute is over.
        assert time.monotonic() - ended < 20
        garden("halt")
        assert vm.wait(timeout=15) == 0
        print("\n".join(re.findall(r"(?:review|app|pair): .*", text)))
    except Exception:
        print(log.read_text(errors="replace")[-6000:])
        raise
    finally:
        if vm.poll() is None:
            vm.kill()
            vm.wait()
        socket.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="rr") as directory:
        exercise(Path(directory))
