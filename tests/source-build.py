"""Exercise build admission and backend failure through garden src on disposable boots."""
import hashlib
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def exercise(directory, runner, image, case):
    name = f"g2test{os.getpid()}"
    socket = Path("_build", name + ".sock").resolve()
    line = "console=hvc0 driver_async_probe=virtio-pci "
    if case == "unavailable":
        line += "loglevel=4 "  # outside the runner's trusted boot profile
    line += "gateway=0 source=1 first=2 -- /apps/gateway.g.bin /apps/source.bin /apps/init.bin"
    with tempfile.TemporaryFile() as log:
        # The VM size every boot uses (run.sh, the CLI, Garden.app): an explicit build must fit
        # the source cell's share at that size.
        vm = subprocess.Popen([runner, "_build/linux/Image", image, line,
                               "2048", "4", "disk=" + str(directory / "disk"), "agent=" + str(socket)],
                              stdout=log, stderr=subprocess.STDOUT)

        def cli(op, *args):
            return subprocess.run(["_build/garden", op, "-n", name, *args], capture_output=True,
                                  text=True, timeout=70)

        try:
            until = time.monotonic() + 20
            while not socket.exists() or cli("ping").returncode:
                if vm.poll() is not None or time.monotonic() >= until:
                    log.seek(0)
                    raise RuntimeError(log.read().decode())
                time.sleep(0.05)
            if case == "diagnostic":
                cli("src", "import", directory / "src").check_returncode()
            hello = cli("src", "build", "tests.hello.main")
            assert hello.returncode == 2 and not hello.stdout, hello
            if case == "unavailable":
                assert "build port unavailable" in hello.stderr, hello.stderr
            elif case == "boundary":
                assert "stage 1 status 1" in hello.stderr and "file not found" in hello.stderr, hello.stderr
            else:
                assert "stage 1 status 1 (diagnostic truncated)" in hello.stderr, hello.stderr[:300]
                assert "G2 diagnostic" in hello.stderr and len(hello.stderr.encode()) < 8400
                clicker = cli("src", "build", "tests.clicker.main")
                assert clicker.returncode == 0, clicker.stderr
            cli("halt").check_returncode()
            vm.wait(timeout=10)
        except Exception:
            log.seek(0)
            print(log.read().decode(), flush=True)
            raise
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            socket.unlink(missing_ok=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="_build") as tmp:
        directory = Path(tmp).resolve()
        with (directory / "disk").open("wb") as disk:
            disk.truncate(16 << 30)
        shutil.copytree("src", directory / "src", ignore=shutil.ignore_patterns(".base"))
        shutil.copytree("_build/Garden.app", directory / "Garden.app", symlinks=True)
        runner = directory / "Garden.app/Contents/MacOS/GardenVM"
        image = directory / "initramfs.cpio"
        header = directory / "obj.h"
        outside = directory / "outside.h"
        outside.write_text("#error worker read outside its SDK\n")
        manifest = Path("_build/initramfs.list").read_text()
        for case in ("diagnostic", "boundary", "unavailable"):
            extra = ('#define f_report _Pragma("GCC error \\"G2 diagnostic ' + 'x' * 9000 +
                     '\\"") f_report\n' if case == "diagnostic" else '#include "/outside.h"\n')
            header.write_text(Path("cell/obj.h").read_text() + "\n" + extra)
            # Each fixture has its own verified image and SDK identity.
            sdk = directory / "sdk"
            sdk.write_bytes(hashlib.sha256(Path("_build/linux-worker/sdk-digest").read_bytes()
                                           + header.read_bytes()).digest())
            listing = directory / "fixture.list"
            listing.write_text(manifest.replace("/cc/cell/obj.h cell/obj.h ", f"/cc/cell/obj.h {header} ")
                               .replace("/cc-sdk _build/linux-worker/sdk-digest ", f"/cc-sdk {sdk} ")
                               + f"\nfile /outside.h {outside} 0444 0 0\n")
            with image.open("wb") as f:
                subprocess.run(["_build/linux/gen_init_cpio", listing], stdout=f, check=True)
            resources = directory / "Garden.app/Contents/Resources/build-images"
            resources.write_bytes(hashlib.sha256(Path("_build/linux/Image").read_bytes()).digest() +
                                  hashlib.sha256(image.read_bytes()).digest())
            exercise(directory, runner, image, case)
        print("source build: bounded diagnostic, retry, guest filesystem boundary and unavailable compiler")
