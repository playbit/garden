"""Exercise build admission and backend failure through garden src on disposable boots."""
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def exercise(directory, runner, case):
    name = f"g2test{os.getpid()}"
    socket = Path("_build", name + ".sock").resolve()
    line = "console=hvc0 driver_async_probe=virtio-pci "
    if case == "unavailable":
        line += "loglevel=4 "  # outside the runner's trusted boot profile
    line += "gateway=0 source=1 first=2 -- /apps/gateway.bin /apps/source.bin /apps/init.bin"
    with tempfile.TemporaryFile() as log:
        # The VM size every boot uses (run.sh, the CLI, Garden.app): an explicit build must fit
        # the source cell's share at that size.
        vm = subprocess.Popen([runner, "_build/linux/Image", "_build/initramfs.cpio", line,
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
                assert "stage 1 status 1" in hello.stderr and "Operation not permitted" in hello.stderr, hello.stderr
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
        shutil.copytree("_build/build-sdk", directory / "build-sdk")
        outside = directory / "outside.h"
        outside.write_text("#error worker read a file outside its SDK\n")
        with (directory / "build-sdk/cell/obj.h").open("a") as header:
            # Hello alone defines f_report. Clicker must still build on the same connection.
            header.write('#define f_report _Pragma("GCC error \\"G2 diagnostic ' + 'x' * 9000 +
                         '\\"") f_report\n')
        runner = directory / "vzrun"
        runner.symlink_to("Garden.app/Contents/MacOS/GardenVM")
        exercise(directory, runner, "diagnostic")
        with (directory / "build-sdk/cell/obj.h").open("a") as header:
            header.write(f'\n#include "{outside}"\n')
        exercise(directory, runner, "boundary")
        exercise(directory, runner, "unavailable")
        print("source build: bounded compiler error, retry, filesystem boundary and unavailable port")
