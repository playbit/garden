"""Save a program in Garden and run it on the next boot, without a NIC."""
import re
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"


def exercise(tmp):
    name = tmp.name
    socket = BUILD / (name + ".sock")
    disk = tmp / "disk"
    with disk.open("wb") as f:
        f.truncate(1 << 30)
    tree = tmp / "src"
    tree.mkdir()
    # Stay alive through inspection of the launched cell's grants.
    replacement = 'fn replacement = print "probe: replacement\\n"\n'
    (tree / "probe.g").write_text('fn original = {\n  print "probe: original\\n"\n  loop { }\n}\n' + replacement)

    def garden(op, *args):
        return subprocess.check_output([BUILD / "garden", op, "-n", name, *args],
                                       cwd=ROOT, text=True, timeout=90)

    pins = {}

    def boot(phase):
        gateway = "/garden/_build/apps/gateway.g.bin" if phase == "install" else "/garden/_build/tests/saved_program.g.bin"
        line = ("console=hvc0 share=garden driver_async_probe=virtio-pci gateway=0 source=1 first=2 -- "
                + gateway + " /garden/_build/apps/source.bin /garden/_build/apps/init.bin")
        log = tmp / phase
        with log.open("wb") as out:
            vm = subprocess.Popen([BUILD / "vzrun", BUILD / "linux/Image", BUILD / "initramfs.cpio",
                                   line, "2048", "4", f"share={ROOT}", f"disk={disk}", f"agent={socket}"],
                                  cwd=ROOT, stdout=out, stderr=subprocess.STDOUT)
        try:
            until = time.monotonic() + 90
            while not socket.exists() or subprocess.run([BUILD / "garden", "ping", "-n", name], cwd=ROOT,
                                                        capture_output=True, timeout=15).returncode:
                assert vm.poll() is None and time.monotonic() < until
                time.sleep(.1)
            if phase == "install":
                garden("src", "import", tree)
                for entry in ("probe.original", "probe.replacement"):
                    digest = garden("src", "hash", "main", entry).split()[0]
                    assert "installed" in garden("src", "add", digest)
                    pins[entry] = digest
            if phase == "save":
                # Neither the old path nor the current Source tree leads to the original.
                (tree / "probe.g").write_text(replacement)
                garden("src", "import", tree)
            if phase == "run":
                cells = garden("cells")
                game = re.search(r"^cell (\d+): game,", cells, re.M)
                assert game, cells
                caps = garden("caps", game[1])
                assert re.findall(r"^slot \d+: (\w+)", caps, re.M) == ["Space", "Space"], caps
                assert garden("src", "status", pins["probe.original"]).startswith("installed ")
            garden("halt")
            assert vm.wait(timeout=15) == 0
            text = log.read_text(errors="replace")
            assert "probe: replacement" not in text
            assert text.count("probe: original") == (phase == "run")
            if phase == "save":
                assert "saved: renamed and reused path" in text
            if phase == "run":
                assert "saved: refused scope, mount, alias, missing pin and malformed records" in text
                assert "saved: ran by FileRef and refused deleted file" in text
            print(f"saved program: {phase} passed")
        except Exception:
            print(log.read_text(errors="replace")[-5000:])
            raise
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)

    for phase in ("install", "save", "run"):
        boot(phase)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="saved") as directory:
        exercise(Path(directory))
